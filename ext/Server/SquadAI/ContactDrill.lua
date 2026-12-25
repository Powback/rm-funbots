-- ContactDrill: a squad in contact fights as a squad, not as single bots. Ported from SquadAI/legacy/SquadLeaderAI.lua
-- onto fun-bots' cross-mod API: whom a bot shoots at and its suppression come from FunBots:BotState, moves go out as
-- FunBots:Command (move with cover / manoeuvre / pinned, and fire).
--
--   contact      a member shoots at an enemy within CONTACT_RANGE; it lasts CONTACT_MEMORY after the last sighting and
--                at most CONTACT_MAX (two squads in cover facing each other once froze a front for 15 minutes), then
--                CONTACT_COOLDOWN passes before the next one. None within CONTACT_NEAR_OBJECTIVE of the objective: there
--                the fight is the objective, and two holding squads deadlocked.
--   base of fire the leader and the automatic rifleman (everyone in a squad under 3): one that shoots unsuppressed
--                fights from where it stands, else it goes to cover facing the enemy; without a target of its own it
--                puts covering fire on an enemy the squad saw
--   manoeuvre    the others: beyond FLANK_RANGE they bound to cover BOUND_STEP nearer, then go to a point beside the
--                enemy, then assault it; the second and on follow the first
--   fall back    half the squad lost against as many enemies as are left of it: everyone to cover FALL_BACK away
--
-- One line per contact ("CONTACT REPORT ...", read by rm-commander's tools/round-report.py).

local LOG = '[SquadLeaderAI] '
local m_Bots = require('SquadAI/Bots')

local CONTACT_RANGE = 90.0     -- metres: an enemy seen farther away is no contact
local CONTACT_MEMORY = 12.0    -- seconds a contact lives on after the last sighting
local CONTACT_MAX = 50.0       -- seconds a contact may hold the squad (half as much again while the flank gets closer)
local CONTACT_COOLDOWN = 40.0  -- seconds after a contact before a new one may start
local CONTACT_NEAR_OBJECTIVE = 70.0 -- metres: this close to the objective the fight is the objective
local CONTACT_JOIN = 60.0      -- metres from the leader: farther members have no role, they move to the leader
local JOIN_EVERY = 12.0        -- seconds between routes for such a member
local COVER_SUPPRESSED = 0.4   -- suppression from which a shooting soldier goes to cover after all
local COVER_RECHECK = 10.0     -- seconds before a base-of-fire bot looks for cover again
local FLANK_OFFSET = 18.0      -- metres beside the enemy the manoeuvre element goes to
local FLANK_RANGE = 50.0       -- metres from the enemy: farther, it first bounds from cover to cover
local FLANK_REACHED = 6.0      -- metres from the flank point: the assault starts
local FLANK_REPLAN_MOVED = 30.0 -- metres the enemy moved: a new flank point
local ASSAULT_REPLAN = 40.0    -- seconds of assault before a new flank is planned
local ASSAULT_REACHED = 10.0   -- metres from the enemy's position: taken
local BOUND_STEP = 22.0        -- metres per bound toward the enemy
local BOUND_MIN = 5.0          -- metres: a shorter bound is not worth it
local BOUND_TIME = 20.0        -- seconds a bound may take
local FALL_BACK = 30.0         -- metres away from the enemy a beaten squad falls back
local FALL_BACK_TIME = 25.0    -- seconds a fall back may take
local FIRE_BURST = 5.0         -- seconds of covering fire per command
local FIRE_ECHO = 2.0          -- seconds after the burst its target may still be in the bot's state sample

local ContactDrill = class('ContactDrill')

local function _Log(p_State, p_Text)
	print(LOG .. string.format('squad %d/%d: %s', p_State.Team, p_State.Squad, p_Text))
end

local function _Report(p_State, p_Kind, p_Text, p_Pos)
	Events:Dispatch('RMCommander:SquadReport', p_State.Team, p_State.Squad, p_Kind, p_Text,
		p_Pos and p_Pos.x or 0, p_Pos and p_Pos.y or 0, p_Pos and p_Pos.z or 0)
end

---The point p_Metres from p_From in the direction of p_To (negative: away from it), its height in proportion.
local function _Toward(p_From, p_To, p_Metres)
	local s_Part = p_Metres / math.max(1.0, m_Bots:Flat(p_From, p_To))
	return Vec3(p_From.x + (p_To.x - p_From.x) * s_Part, p_From.y + (p_To.y - p_From.y) * math.max(0.0, s_Part), p_From.z + (p_To.z - p_From.z) * s_Part)
end

---The enemies the squad is shooting at: positions and players. A bot that only fires a burst it was told to fire
---(covering fire at somebody out of sight) sees nobody: counting it kept every contact alive until its time limit.
local function _Sightings(p_State, p_Alive, p_Now)
	local s_Positions, s_Players = {}, {}
	local s_Bursts = p_State.Contact and p_State.Contact.Bursts or {}
	for _, l_Bot in ipairs(p_Alive) do
		local s_Row = m_Bots:State(l_Bot)
		local s_Id = s_Row and m_Bots:Int(s_Row.s) or 0
		local s_Burst = s_Bursts[l_Bot.id]
		if s_Id ~= 0 and not (s_Burst ~= nil and s_Burst.Target == s_Id and p_Now - s_Burst.At < FIRE_BURST + FIRE_ECHO) then
			local s_Target = PlayerManager:GetPlayerById(s_Id)
			if m_Bots:Alive(s_Target) and s_Target.teamId ~= p_State.Team and m_Bots:Pos(l_Bot):Distance(m_Bots:Pos(s_Target)) <= CONTACT_RANGE then
				s_Positions[#s_Positions + 1] = m_Bots:Pos(s_Target)
				s_Players[s_Id] = s_Target
			end
		end
	end
	return s_Positions, s_Players
end

local function _Centroid(p_Positions)
	local s_X, s_Y, s_Z = 0, 0, 0
	for _, l_Pos in ipairs(p_Positions) do s_X, s_Y, s_Z = s_X + l_Pos.x, s_Y + l_Pos.y, s_Z + l_Pos.z end
	return Vec3(s_X / #p_Positions, s_Y / #p_Positions, s_Z / #p_Positions)
end

---To cover from the enemy near p_Near: goes on when pinned, going to cover is the answer to being pinned.
local function _ToCover(p_State, p_Bot, p_Near, p_Enemy)
	return m_Bots:Walk(p_State, p_Bot, p_Near:Clone(), { manoeuvre = true, pinned = true, cover = { x = p_Enemy.x, y = p_Enemy.y, z = p_Enemy.z } })
end

local function _Ended(p_Id)
	local s_Status = m_Bots:Status(p_Id)
	return s_Status == 'done' or s_Status == 'failed', s_Status
end

---Outcome (over, timeout, taken, fellback, wiped), duration, members at the start and the end, enemies seen and dead by
---now, seconds until the first member was in cover, covering-fire bursts, how far the flank got.
local function _ContactReport(p_State, p_Contact, p_Left, p_Now, p_Outcome)
	local s_Seen, s_Dead = 0, 0
	for l_Id in pairs(p_Contact.Seen) do
		s_Seen = s_Seen + 1
		if not m_Bots:Alive(PlayerManager:GetPlayerById(l_Id)) then s_Dead = s_Dead + 1 end
	end
	local s_More = p_Contact.Flank.Best and string.format(', flank point closest %.0f m (replans %d)', p_Contact.Flank.Best, p_Contact.Flank.Replans) or ''
	if p_Contact.Bounds > 0 then s_More = s_More .. string.format(', bounds %d', p_Contact.Bounds) end
	if p_Contact.Fighting > 0 then s_More = s_More .. string.format(', fought from position %d', p_Contact.Fighting) end
	print(LOG .. string.format('CONTACT REPORT team %d squad %d: outcome %s, %d s, members %d -> %d (lost %d), enemies seen %d, dead now %d, first in cover %s, bursts %d, flank %s%s',
		p_State.Team, p_State.Squad, p_Outcome, math.floor(p_Now - p_Contact.Since), p_Contact.Start, p_Left, math.max(0, p_Contact.Start - p_Left),
		s_Seen, s_Dead, p_Contact.CoverFirst and string.format('%.1f s', p_Contact.CoverFirst) or '-', p_Contact.BurstCount, p_Contact.FlankReached, s_More))
end

---The contact is over: the squad gathers and goes on with its objective.
local function _End(p_State, p_Left, p_Now, p_Outcome)
	_ContactReport(p_State, p_State.Contact, p_Left, p_Now, p_Outcome)
	_Report(p_State, 'clear', p_Outcome == 'timeout' and 'pushing through' or 'contact over, moving on')
	p_State.Contact = nil
	p_State.ContactCooldown = p_Now + CONTACT_COOLDOWN
	p_State.Placed = {}
	p_State.LeaderCmd = nil
	if p_State.Phase == 'move' or p_State.Phase == 'engage' then
		p_State.Phase = 'gather'
		p_State.GatherSince = p_Now
	end
end

---Nobody of the squad is left (SquadLeaderAI): the contact ends as 'wiped'.
function ContactDrill:Wiped(p_State, p_Now)
	if p_State.Contact ~= nil then _End(p_State, 0, p_Now, 'wiped') end
end

---A member respawned (SquadLeaderAI): its place in the fight is gone, it has to come up again.
function ContactDrill:Respawned(p_State, p_PlayerId)
	local s_Contact = p_State.Contact
	if s_Contact ~= nil then s_Contact.Role[p_PlayerId], s_Contact.Cover[p_PlayerId], s_Contact.Bursts[p_PlayerId] = nil, nil, nil end
end

---Start, refresh or end the squad's contact. nil: no contact this tick.
local function _Track(p_State, p_Leader, p_Alive, p_Target, p_Now)
	local s_Contact = p_State.Contact
	if s_Contact == nil then
		if p_Now < (p_State.ContactCooldown or -1.0) then return nil end
		if p_Target ~= nil and m_Bots:Flat(m_Bots:Pos(p_Leader), p_Target) < CONTACT_NEAR_OBJECTIVE then return nil end
	else
		local s_FallBack = s_Contact.FallBack
		local s_Limit = s_Contact.Flank.Progressing and CONTACT_MAX * 1.5 or CONTACT_MAX
		local s_Outcome = nil
		if s_Contact.Taken then
			s_Outcome = 'taken'
		elseif s_FallBack ~= nil then
			if s_FallBack.Done or p_Now - s_FallBack.At > FALL_BACK_TIME then s_Outcome = 'fellback' end
		elseif p_Now - s_Contact.Since > s_Limit then
			s_Outcome = 'timeout'
		end
		if s_Outcome ~= nil then return _End(p_State, #p_Alive, p_Now, s_Outcome) end
	end
	local s_Positions, s_Players = _Sightings(p_State, p_Alive, p_Now)
	if #s_Positions > 0 then
		local s_Enemy = _Centroid(s_Positions)
		if s_Contact == nil then
			s_Contact = { Since = p_Now, Start = #p_Alive, Seen = {}, Cover = {}, Bursts = {}, BurstCount = 0, Join = {}, Role = {}, Flank = { Replans = 0 },
				FlankReached = 'none', Bounds = 0, Fighting = 0 }
			p_State.Contact = s_Contact
			_Log(p_State, string.format('CONTACT %d enemies at (%d, %d), %d of us', #s_Positions, math.floor(s_Enemy.x), math.floor(s_Enemy.z), #p_Alive))
			_Report(p_State, 'contact', string.format('contact, %d enemies', #s_Positions), s_Enemy)
		end
		s_Contact.Enemy, s_Contact.Players, s_Contact.LastSeen = s_Enemy, s_Players, p_Now
		for l_Id in pairs(s_Players) do s_Contact.Seen[l_Id] = true end
	elseif s_Contact ~= nil and s_Contact.FallBack == nil and p_Now - s_Contact.LastSeen > CONTACT_MEMORY then
		return _End(p_State, #p_Alive, p_Now, 'over')
	end
	return s_Contact
end

---A beaten squad: everyone to cover FALL_BACK away from the enemy.
local function _FallBack(p_State, p_Contact, p_Leader, p_Alive, p_Now)
	local s_FallBack = p_Contact.FallBack
	if s_FallBack == nil then
		if p_Contact.Start < 3 or (p_Contact.Start - #p_Alive) * 2 < p_Contact.Start then return false end
		local s_Enemies = 0
		for _, l_Player in pairs(p_Contact.Players) do if m_Bots:Alive(l_Player) then s_Enemies = s_Enemies + 1 end end
		if s_Enemies < #p_Alive then return false end
		s_FallBack = { At = p_Now, Point = _Toward(m_Bots:Pos(p_Leader), p_Contact.Enemy, -FALL_BACK), Commands = {} }
		p_Contact.FallBack = s_FallBack
		_Log(p_State, string.format('falling back, %d of %d left against %d', #p_Alive, p_Contact.Start, s_Enemies))
		_Report(p_State, 'fallback', 'falling back', s_FallBack.Point)
	end
	local s_Done = true
	for _, l_Bot in ipairs(p_Alive) do
		if s_FallBack.Commands[l_Bot.id] == nil then s_FallBack.Commands[l_Bot.id] = _ToCover(p_State, l_Bot, s_FallBack.Point, p_Contact.Enemy) end
		if not _Ended(s_FallBack.Commands[l_Bot.id]) then s_Done = false end
	end
	s_FallBack.Done = s_Done
	return true
end

local function _BaseOfFire(p_State, p_Contact, p_Fire, p_Now)
	for _, l_Bot in ipairs(p_Fire) do
		local s_Row = m_Bots:State(l_Bot) or {}
		local s_Shooting = m_Bots:Int(s_Row.s) ~= 0
		local s_Winning = s_Shooting and (tonumber(s_Row.sup) or 0) < COVER_SUPPRESSED
		local s_Cover = p_Contact.Cover[l_Bot.id]
		if s_Winning and s_Cover == nil then
			-- shooting and not suppressed: moving to cover would cost it a line of fire that works
			p_Contact.Cover[l_Bot.id] = { At = p_Now, Fighting = true }
			p_Contact.Fighting = p_Contact.Fighting + 1
			m_Bots:Hold(p_State, l_Bot)
		elseif not s_Winning and (s_Cover == nil or s_Cover.Fighting or p_Now - s_Cover.At > COVER_RECHECK) then
			p_Contact.Cover[l_Bot.id] = { At = p_Now, Command = _ToCover(p_State, l_Bot, m_Bots:Pos(l_Bot), p_Contact.Enemy) }
		elseif s_Cover.Command ~= nil and p_Contact.CoverFirst == nil and m_Bots:Status(s_Cover.Command) == 'done' then
			p_Contact.CoverFirst = p_Now - p_Contact.Since
		end
		-- covering fire: no target of its own, one burst after the other on an enemy the squad saw
		local s_Burst = p_Contact.Bursts[l_Bot.id]
		if not s_Shooting and (s_Burst == nil or p_Now - s_Burst.At > FIRE_BURST + FIRE_ECHO) then
			for l_Id, l_Player in pairs(p_Contact.Players) do
				if m_Bots:Alive(l_Player) then
					m_Bots:Fire(p_State, l_Bot, l_Id, FIRE_BURST)
					p_Contact.Bursts[l_Bot.id] = { At = p_Now, Target = l_Id }
					p_Contact.BurstCount = p_Contact.BurstCount + 1
					break
				end
			end
		end
	end
end

---A point FLANK_OFFSET beside the enemy, seen from p_From; p_Side 1 or -1.
local function _FlankPoint(p_From, p_Enemy, p_Side)
	local s_Len = math.max(1.0, m_Bots:Flat(p_From, p_Enemy))
	local s_Dx, s_Dz = (p_Enemy.x - p_From.x) / s_Len, (p_Enemy.z - p_From.z) / s_Len
	return Vec3(p_Enemy.x - s_Dz * FLANK_OFFSET * p_Side, p_Enemy.y, p_Enemy.z + s_Dx * FLANK_OFFSET * p_Side)
end

local MANOEUVRE = { manoeuvre = true }

local function _Assault(p_State, p_Contact, p_Lead, p_Now)
	local s_Flank = p_Contact.Flank
	s_Flank.Stage, s_Flank.At = 'assault', p_Now
	p_Contact.FlankReached = 'assault'
	m_Bots:Walk(p_State, p_Lead, p_Contact.Enemy:Clone(), MANOEUVRE)
	_Log(p_State, string.format('%s assaults from the flank', p_Lead.name))
end

---The first of the manoeuvre element: bounds, flank point, assault.
local function _Manoeuvre(p_State, p_Contact, p_Lead, p_Fire, p_Now)
	local s_Flank, s_Enemy = p_Contact.Flank, p_Contact.Enemy
	local s_Pos = m_Bots:Pos(p_Lead)
	local s_ToEnemy = m_Bots:Flat(s_Pos, s_Enemy)
	if s_Flank.Lead ~= p_Lead.id then -- another lead (the first one died): from the start
		s_Flank.Lead, s_Flank.Stage, s_Flank.Best = p_Lead.id, nil, nil
	end
	local s_Ended, s_Status = _Ended(s_Flank.Command)

	if s_Flank.Stage == 'bound' then
		if s_Status == 'done' then
			p_Contact.Bounds = p_Contact.Bounds + 1
			s_Flank.Progressing = true
		elseif s_Status ~= 'failed' and p_Now - s_Flank.At <= BOUND_TIME then
			return
		end
		s_Flank.Stage = nil
	elseif s_Flank.Stage == 'flank' then
		local s_D = m_Bots:Flat(s_Pos, s_Flank.Point)
		s_Flank.Progressing = s_Flank.Best == nil or s_D < s_Flank.Best - 2.0
		s_Flank.Best = math.min(s_Flank.Best or s_D, s_D)
		if s_D < FLANK_REACHED or s_Status == 'done' then return _Assault(p_State, p_Contact, p_Lead, p_Now) end
		if s_Status == 'failed' then
			if s_Flank.OtherSide then return _Assault(p_State, p_Contact, p_Lead, p_Now) end
			s_Flank.OtherSide, s_Flank.Side, s_Flank.Best = true, -s_Flank.Side, nil
			s_Flank.Point = _FlankPoint(s_Pos, s_Enemy, s_Flank.Side)
			s_Flank.Command = m_Bots:Walk(p_State, p_Lead, s_Flank.Point, MANOEUVRE)
			return
		end
		if m_Bots:Flat(s_Flank.Enemy, s_Enemy) <= FLANK_REPLAN_MOVED or p_Now - s_Flank.At <= 10.0 then return end
		s_Flank.Stage = nil
	elseif s_Flank.Stage == 'assault' then
		if s_ToEnemy < ASSAULT_REACHED then
			for _, l_Bot in ipairs(p_Fire) do m_Bots:Walk(p_State, l_Bot, s_Enemy:Clone(), MANOEUVRE) end
			p_Contact.FlankReached = 'taken'
			p_Contact.Taken = true
			_Log(p_State, 'position taken, moving up')
			return
		end
		if p_Now - s_Flank.At <= ASSAULT_REPLAN then return end
		s_Flank.Stage = nil
	end

	-- a new step: a bound to cover nearer to the enemy while it is far, else its flank
	s_Flank.At, s_Flank.Enemy = p_Now, s_Enemy
	local s_Step = math.min(BOUND_STEP, s_ToEnemy - FLANK_RANGE * 0.6)
	if s_ToEnemy > FLANK_RANGE and s_Step >= BOUND_MIN and not (s_Ended and s_Status == 'failed') then
		s_Flank.Stage = 'bound'
		s_Flank.Command = _ToCover(p_State, p_Lead, _Toward(s_Pos, s_Enemy, s_Step), s_Enemy)
		if p_Contact.FlankReached == 'none' then p_Contact.FlankReached = 'bound' end
		return
	end
	s_Flank.Stage, s_Flank.OtherSide, s_Flank.Best = 'flank', false, nil
	s_Flank.Replans = s_Flank.Replans + 1
	s_Flank.Side = MathUtils:GetRandomInt(0, 1) == 1 and 1 or -1
	s_Flank.Point = _FlankPoint(s_Pos, s_Enemy, s_Flank.Side)
	s_Flank.Command = m_Bots:Walk(p_State, p_Lead, s_Flank.Point, MANOEUVRE)
	if p_Contact.FlankReached == 'none' or p_Contact.FlankReached == 'bound' then p_Contact.FlankReached = 'flank' end
end

---One squad, every tick. true: the squad is in contact, the drill moves it this tick.
---@param p_Target Vec3|nil the objective
---@param p_Carer Player|nil the member at work on a mate
---@param p_IsGunner fun(player: Player): boolean automatic rifleman?
function ContactDrill:Update(p_State, p_Leader, p_Alive, p_Target, p_Carer, p_IsGunner, p_Now)
	local s_Contact = _Track(p_State, p_Leader, p_Alive, p_Target, p_Now)
	if s_Contact == nil then return false end
	if _FallBack(p_State, s_Contact, p_Leader, p_Alive, p_Now) then return true end

	local s_Fire, s_Move = {}, {}
	local s_LeaderPos = m_Bots:Pos(p_Leader)
	for _, l_Bot in ipairs(p_Alive) do
		if l_Bot ~= p_Leader and not s_Contact.Role[l_Bot.id] and m_Bots:Flat(m_Bots:Pos(l_Bot), s_LeaderPos) > CONTACT_JOIN then
			-- respawned at a main or fell far behind: to the leader
			if p_Now - (s_Contact.Join[l_Bot.id] or -1000.0) > JOIN_EVERY then
				s_Contact.Join[l_Bot.id] = p_Now
				m_Bots:Walk(p_State, l_Bot, s_LeaderPos:Clone(), { manoeuvre = true, pinned = true })
			end
		elseif l_Bot ~= p_Carer then
			s_Contact.Role[l_Bot.id] = true -- keeps it: the flank may lead farther than CONTACT_JOIN from the leader
			local s_List = (l_Bot == p_Leader or #p_Alive < 3 or p_IsGunner(l_Bot)) and s_Fire or s_Move
			s_List[#s_List + 1] = l_Bot
		end
	end
	if #s_Move == 1 and #s_Fire > 2 then s_Move[2] = table.remove(s_Fire) end -- a pair flanks, never one alone

	_BaseOfFire(p_State, s_Contact, s_Fire, p_Now)
	if s_Move[1] ~= nil then
		_Manoeuvre(p_State, s_Contact, s_Move[1], s_Fire, p_Now)
		for l_Index = 2, #s_Move do m_Bots:Follow(p_State, s_Move[l_Index], s_Move[1]) end
	end
	return true
end

return ContactDrill()
