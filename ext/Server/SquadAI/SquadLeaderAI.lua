---@class SquadLeaderAI
---@overload fun():SquadLeaderAI
SquadLeaderAI = class('SquadLeaderAI')

-- The squad leader of a bot squad, as a squad leader: the commander (CommanderAI, or a human in the browser through
-- the executor) gives the SQUAD an objective; the leader runs it with its people. Ported from the version that ran
-- inside fun-bots (SquadAI/legacy/SquadLeaderAI.lua, not loaded) onto fun-bots' cross-mod API: positions, health,
-- squads and kits come from the engine and RealityMod, movement goes out as FunBots:Command (SquadAI/Bots.lua).
--
--   gather   the squad meets where most of it stands (the member closest to all the others: RealityMod may spawn a
--            squad over several base spawn points 200 m apart); far bots are routed there, near ones follow the
--            leader, until the squad is together, then it moves out
--   move     the leader walks the mesh route to the objective; the members follow on its trail (or keep a wedge:
--            MOVE_FORMATION); a straggler is routed back to the leader; the leader paces the squad by the MEDIAN
--            member distance: it halts above PACE_HALT m and walks on at PACE_GO m, or when the squad stops
--            closing in (PACE_STALL: a stuck or fighting squad still gets there)
--            leader blocked by its own squad in a corridor: everybody walks on by himself for a while
--   engage   at the objective: the members take posts around it (attack: inside the flag radius, defend: a loose
--            ring), the leader holds the middle; 'fob': the leader drops the crates and places the FOB
--   hold     everybody holds (PreGame in main, after the round)
--   care     a medic goes to a downed or badly hurt mate and revives / heals it; a rifleman resupplies a mate low
--            on ammo (RealityMod's own functions, over RMCommander:* events)
--   rally    with the squad together and no enemy near, the leader puts a rally point down (cooldown)
--   contact  away from the objective the squad fights as a squad (SquadAI/ContactDrill): base of fire, flank, fall
--            back; reported (RMCommander:SquadReport 'contact', which sends a defending squad to help)
--   ride     a long way to go and a transport near: the squad rides (SquadAI/Rides), the leader drives
--   human-led squads: the bots follow the human squad leader, or carry out its SL marker (RealityMod's MarkerType)
--
-- Kits are roles: the leader takes the squad leader kit, the first member the medic kit, the second the automatic
-- rifleman kit, the rest rifleman (ammo bags) - handed to RealityMod on every spawn (Executor/RMSpawn).
--
-- Beside the phases: rides (Rides), armour crews (Armour), the launcher bot after enemy armour (LauncherHunt).

local LOG = '[SquadLeaderAI] '
local m_Bots = require('SquadAI/Bots')
local m_ContactDrill = require('SquadAI/ContactDrill')
local m_Rides = require('SquadAI/Rides')
local m_Armour = require('SquadAI/Armour')
local m_LauncherHunt = require('SquadAI/LauncherHunt')
local m_Demolition = require('SquadAI/Demolition')

local TICK = 0.5               -- game seconds between squad updates
local ARRIVE = 8.0             -- metres: the leader is at the objective
local SPREAD_ATTACK = 9.0      -- metres: members around an attacked flag
local SPREAD_DEFEND = 16.0     -- metres: members around a defended point
local COVER_FORWARD = 10.0     -- metres: a defender's post is moved this far towards the enemy...
local COVER_SEARCH = 16.0      -- ...and lies in cover at most this far from there (fun-bots' COVER_SEARCH)
local GATHER_RANGE = 25.0      -- metres: the squad counts as together
local GATHER_WAIT = 20.0       -- seconds of gathering after which a squad with its median member within GATHER_RANGE goes
local GATHER_MAX = 90.0        -- seconds of gathering at most (then it goes anyway)
local REGROUP_SPREAD = 45.0    -- metres: a member farther than this from the leader is routed back to it
local LEADER_REISSUE = 20.0    -- seconds between fresh routes for the leader on the move
local LEADER_FAILS = 3         -- routes in a row that fail before the squad reports the objective failed
local REPLAN_MEMBERS = 15.0    -- seconds between checks of the members' posts at the objective
local FORMATION_EVERY = 2.5    -- seconds between formation slot updates on the move
local FORMATION_SLOTS = {      -- wedge behind the leader: right, left, rear right, rear left, ... (metres: side, back)
	{ 5.0, 6.0 }, { -5.0, 6.0 }, { 9.0, 12.0 }, { -9.0, 12.0 }, { 3.0, 17.0 }, { -3.0, 17.0 }, { 0.0, 22.0 },
}
local FORMATION_LOST = 45.0    -- metres from the slot: the member is routed to the leader instead of going straight
local STRAGGLER_EVERY = 12.0   -- seconds between routes for a straggler
-- How members move with the leader: 'follow' = on its trail (fun-bots' following), 'wedge' = straight to wedge slots
-- every FORMATION_EVERY s. Measured live (XP1_001 AAS, 3 squads of 5 a side, docs/STATUS.md): the wedge let the
-- members fall 60-90 m behind (median) on a 400-500 m move; the trail keeps them together.
local MOVE_FORMATION = 'follow'
local FOLLOW_RANGE = 30.0      -- metres: in the gather, a member this close follows the leader (farther: routed)
local REJOIN_RANGE = 15.0      -- metres: a straggler routed to the leader follows its trail again from here (a new
                               -- follow starts an empty trail: from 30 m a member of a halted leader stood and waited)
-- Pacing. The members move at the leader's speed (its trail, sprint), so a gap never closes while it walks: it closes
-- only while the leader halts. Measured live (XP1_001 AAS, 15 a side): a halt of at most 15 s once most members were
-- 40 m behind left squads at a 30-66 m median for whole moves; the median is what the squad looks like.
local PACE_HALT = 22.0         -- metres: median member distance to the leader above which it halts
local PACE_GO = 12.0           -- metres: ... and at or below which it walks on
local PACE_STALL = 8.0         -- seconds without the median getting 2 m smaller: walk on anyway (stuck, fighting)
local PACE_COOLDOWN = 10.0     -- seconds the leader walks after a stalled halt before it may halt again
local RALLY_COOLDOWN = 150.0   -- RealityMod's rallyPointCooldownTimer
local RALLY_ENEMY_RANGE = 55.0 -- RM refuses with an enemy within 50 m
local CARE_RANGE = 2.2         -- metres: stand at the mate for heal / ammo (RealityMod: 2.5)
local REVIVE_RANGE = 3.8       -- metres: ... for a revive (RealityMod: 4)
local CARE_NEAR = 1.5          -- metres: how close the carer walks (a move ends 3 m short: no carer ever got into range)
local HURT_BELOW = 45          -- HP: a mate below this gets the medic
local REVIVE_WAIT = 4.0        -- seconds a bot lies down before a medic goes (RM: a human would call)
local AMMO_LOW_MAGS = 1        -- spare magazines below which a rifleman resupplies the mate
local JAM_SECONDS = 6.0        -- a walking leader that has not moved JAM_MOVE for this long, with a member within
local MAKE_WAY = 5.0           -- metres: a bot of another squad that is stuck this near the leader: it does not halt there
local MAKE_WAY_STUCK = 3.0     -- seconds it has not got on
local JAM_MOVE = 1.5           -- JAM_RANGE metres of it: the squad stands in its own way (a narrow corridor)
local JAM_RANGE = 3.0
local JAM_FILE = 12.0          -- seconds every member then walks to the objective by itself
local FROZEN_SECONDS = 45.0    -- a member that has somewhere to go and has not moved FROZEN_MOVE for this long is stuck
local FROZEN_MOVE = 1.5        -- metres
local STATUS_EVERY = 30.0      -- seconds between the per-squad log lines
local TRACE_EVERY = 5.0        -- seconds between the per-member trace lines of a moving squad (fun-bots' BotState)

-- Insurgency, the side that destroys the caches: one squad mate has the C4 (RealityMod allows three a team)
local KIT_ROLES_C4 = { 'Medic', 'CombatEngineer', 'AutomaticRifleman', 'LightAntiTank', 'Rifleman', 'Rifleman', 'Rifleman', 'Rifleman' }
local KIT_ROLES = { 'Medic', 'AutomaticRifleman', 'LightAntiTank', 'Rifleman', 'Rifleman', 'Rifleman', 'Rifleman', 'Rifleman' }

-- a human squad leader's SL marker (RealityMod MarkerType): Attack = assault there, Move/Observe/Defend = go and hold
local SL_KINDS = { [1] = 'attack', [2] = 'observe', [3] = 'move', [4] = 'defend' }
local SL_ARRIVE = 4.0     -- metres from its spot: arrived, holds
local SL_SPREAD = 5.0     -- metres between the bots around the marker
local SL_REISSUE = 15.0   -- seconds before a walk that went nowhere is issued again

function SquadLeaderAI:__init()
	self.m_Squads = {}  -- "team:squad" -> state
	self.m_Next = 0.0
	self.m_Kits = {}    -- playerId -> RealityMod kit name (RMState)
	Events:Subscribe('UpdateManager:Update', self, function(p_Self, p_DeltaTime, p_Pass)
		if p_Pass == UpdatePass.UpdatePass_PostFrame then p_Self:OnUpdate() end
	end)
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_Squads = {} end)
	Events:Subscribe('RMCommander:RMState', self, function(p_Self, p_State)
		if type(p_State) == 'table' and type(p_State.kits) == 'table' then p_Self.m_Kits = p_State.kits end
		p_Self.m_Insurgency = type(p_State) == 'table' and type(p_State.caches) == 'table'
	end)
	-- a respawn clears fun-bots' command on the bot (ResetSpawnVars): it needs its command again
	Events:Subscribe('Player:Respawn', self, function(p_Self, p_Player)
		for _, l_State in pairs(p_Self.m_Squads) do
			l_State.Cmd[p_Player.id] = nil
			l_State.Placed[p_Player.id] = nil
			l_State.Anchors[p_Player.id] = nil
			m_ContactDrill:Respawned(l_State, p_Player.id)
		end
	end)
	Events:Subscribe('RMCommander:LogisticsResult', self, self.OnLogisticsResult)
	Events:Subscribe('RMCommander:VehicleSquadResult', self, self.OnVehicleSquadResult)
	Events:Subscribe('RMCommander:SLOrder', self, self.OnSLOrder)
end

local function _Key(p_Team, p_Squad)
	return string.format('%d:%d', m_Bots:Int(p_Team), m_Bots:Int(p_Squad))
end

local function _State(self, p_Team, p_Squad)
	local s_Key = _Key(p_Team, p_Squad)
	local s_State = self.m_Squads[s_Key]
	if s_State == nil then
		s_State = { Team = m_Bots:Int(p_Team), Squad = m_Bots:Int(p_Squad), Objective = nil, Phase = 'idle', LeaderId = nil,
			OrderId = nil, RallyAt = -1000.0, Placed = {}, Cmd = {}, Care = nil, GatherSince = nil, LastPlace = -1000.0,
			Done = false, DownSince = {}, Anchors = {} }
		self.m_Squads[s_Key] = s_State
	end
	return s_State
end

local function _Log(p_Text)
	print(LOG .. p_Text)
end

local function _Kit(self, p_Player)
	local s_Kit = self.m_Kits[p_Player.id] or self.m_Kits[tostring(p_Player.id)]
	return type(s_Kit) == 'string' and s_Kit or ''
end

local function _SpareMags(p_Player)
	local s_Ok, s_Mags = pcall(function()
		local s_Primary = p_Player.soldier.weaponsComponent.weapons[1]
		if s_Primary == nil or s_Primary.primaryAmmo == nil or s_Primary.primaryAmmo <= 0 then return 99 end
		return math.floor((s_Primary.secondaryAmmo or 0) / s_Primary.primaryAmmo)
	end)
	return s_Ok and s_Mags or 99
end

local function _Report(p_State, p_Status, p_Note)
	if p_State.OrderId == nil or p_State.Reported == p_Status then return end
	p_State.Reported = p_Status
	Events:Dispatch('RMCommander:OrderStatus', p_State.OrderId, p_Status, p_Note or '')
end

local function _SquadReport(p_State, p_Kind, p_Text, p_Pos)
	local s_X, s_Y, s_Z = 0, 0, 0
	if p_Pos ~= nil then s_X, s_Y, s_Z = p_Pos.x, p_Pos.y, p_Pos.z end
	Events:Dispatch('RMCommander:SquadReport', p_State.Team, p_State.Squad, p_Kind, p_Text, s_X, s_Y, s_Z)
end

---The ground under a map position (SL markers carry x and z only).
local function _Ground(p_X, p_Z, p_Near)
	local s_Ok, s_Hits = pcall(function()
		return RaycastManager:CollisionRaycast(Vec3(p_X, 500.0, p_Z), Vec3(p_X, -50.0, p_Z), 1, 0,
			RayCastFlags.DontCheckWater | RayCastFlags.DontCheckCharacter | RayCastFlags.DontCheckRagdoll)
	end)
	if s_Ok and s_Hits ~= nil and #s_Hits > 0 and s_Hits[1].position ~= nil then return s_Hits[1].position.y end
	return p_Near or 0.0
end

---Positions around a point for n members: a ring.
local function _Ring(p_Centre, p_Radius, p_Count, p_Index)
	local s_Angle = (p_Index - 1) / math.max(1, p_Count) * 2 * math.pi
	return Vec3(p_Centre.x + math.cos(s_Angle) * p_Radius, p_Centre.y, p_Centre.z + math.sin(s_Angle) * p_Radius)
end

-- ─── human squad leaders ────────────────────────────────────────────────────

---The squad's human squad leader, or nil.
local function _HumanLeader(p_Team, p_Squad)
	for _, l_Player in pairs(PlayerManager:GetPlayersBySquad(p_Team, p_Squad)) do
		if l_Player.isSquadLeader and not m_Bots:IsBot(l_Player) then return l_Player end
	end
	return nil
end

---Is a squad led by a human squad leader? (CommanderAI leaves such squads alone.)
function SquadLeaderAI:IsHumanLed(p_Team, p_Squad)
	local s_Squad = m_Bots:Int(p_Squad)
	return s_Squad ~= 0 and _HumanLeader(m_Bots:Int(p_Team), s_Squad) ~= nil
end

---RealityMod: a squad leader set (marker type 1-6) or deleted (0) the squad's marker. The same marker again changes
---nothing (RealityMod sends a marker twice).
function SquadLeaderAI:OnSLOrder(p_Team, p_Squad, p_MarkerType, p_X, p_Z, p_PlayerId)
	local s_State = _State(self, p_Team, p_Squad)
	local s_Kind = SL_KINDS[m_Bots:Int(p_MarkerType)]
	local s_Old = s_State.SLOrder
	if s_Kind == nil then
		if s_Old ~= nil then
			s_State.SLOrder = nil
			_Log(string.format('squad %d/%d: SL marker removed, bots follow the squad leader', s_State.Team, s_State.Squad))
		end
		return
	end
	local s_X, s_Z = tonumber(p_X) or 0, tonumber(p_Z) or 0
	if s_Old ~= nil and s_Old.Kind == s_Kind and math.abs(s_Old.Pos.x - s_X) < 1.0 and math.abs(s_Old.Pos.z - s_Z) < 1.0 then return end
	local s_Human = _HumanLeader(s_State.Team, s_State.Squad)
	local s_Near = s_Human and s_Human.soldier and s_Human.soldier.worldTransform.trans.y or nil
	s_State.SLOrder = { Kind = s_Kind, Pos = Vec3(s_X, _Ground(s_X, s_Z, s_Near), s_Z), Spots = {} }
	_Log(string.format('squad %d/%d: SL order %s at (%.0f, %.0f)', s_State.Team, s_State.Squad, s_Kind, s_X, s_Z))
	_SquadReport(s_State, 'sl-order', s_Kind .. ', moving', s_State.SLOrder.Pos)
end

function SquadLeaderAI:_HumanLed(p_State, p_Human, p_Alive, p_Now)
	if not p_State.HumanLed then
		p_State.HumanLed = true
		p_State.Objective, p_State.Phase, p_State.Care, p_State.Contact = nil, 'idle', nil, nil
		_Log(string.format('squad %d/%d: led by the human %s', p_State.Team, p_State.Squad, tostring(p_Human.name)))
	end
	local s_Order = p_State.SLOrder
	if s_Order == nil then
		if m_Bots:Alive(p_Human) then
			for _, l_Bot in ipairs(p_Alive) do m_Bots:Follow(p_State, l_Bot, p_Human) end
		end
		return
	end
	for l_Index, l_Bot in ipairs(p_Alive) do
		local s_Spot = _Ring(s_Order.Pos, SL_SPREAD, #p_Alive, l_Index)
		local s_Cmd = p_State.Cmd[l_Bot.id]
		local s_Here = m_Bots:Pos(l_Bot)
		if m_Bots:Flat(s_Here, s_Spot) > SL_ARRIVE then
			if s_Cmd == nil or s_Cmd.Kind ~= 'move' or s_Cmd.Target == nil or m_Bots:Flat(s_Cmd.Target, s_Spot) > 1.0
				or p_Now - s_Cmd.At > SL_REISSUE then
				m_Bots:Walk(p_State, l_Bot, s_Spot)
			end
		end
	end
end

-- ─── commander interface ────────────────────────────────────────────────────

---The commander's objective for a squad: { kind = attack|defend|move|hold|fob|regroup, x, y, z, ref, orderId,
---armour = RealityMod vehicle name the squad crews, threat = { x, y, z } where the enemy comes from }
function SquadLeaderAI:SetObjective(p_Team, p_Squad, p_Objective)
	local s_State = _State(self, p_Team, p_Squad)
	local s_Old = s_State.Objective
	local s_Same = s_Old ~= nil and p_Objective ~= nil and s_Old.kind == p_Objective.kind
		and math.abs(s_Old.x - p_Objective.x) < 3 and math.abs(s_Old.z - p_Objective.z) < 3
	s_State.Objective = p_Objective
	s_State.OrderId = p_Objective and p_Objective.orderId or s_State.OrderId
	if not s_Same then
		s_State.Phase = p_Objective == nil and 'idle' or (p_Objective.kind == 'hold' and 'hold' or 'gather')
		s_State.GatherSince = nil
		s_State.Placed = {}
		s_State.Done = false
		s_State.Reported = nil
		s_State.LeaderFails = 0
		s_State.LeaderCmd = nil
		s_State.WaitSince, s_State.WaitedAt = nil, nil
		if p_Objective ~= nil then
			_Log(string.format('squad %d/%d: objective %s at (%.0f, %.0f) %s', s_State.Team, s_State.Squad, tostring(p_Objective.kind),
				p_Objective.x or 0, p_Objective.z or 0, tostring(p_Objective.ref or '')))
		end
	elseif s_State.OrderId ~= nil and s_State.Done then
		-- the same objective under a new order id (the database copy of an automatic order): report it there too
		s_State.Reported = nil
		_Report(s_State, 'done', 'at the objective')
	end
end

---A human took the squad (an order of theirs): the squad leader AI lets go of it until the commander AI assigns it
---again. The human's order takes the bots itself (fun-bots: a newer command wins), so nothing is sent here.
function SquadLeaderAI:Release(p_Team, p_Squad)
	local s_State = self.m_Squads[_Key(p_Team, p_Squad)]
	if s_State == nil then return end
	s_State.Objective = nil
	s_State.OrderId = nil
	s_State.Phase = 'idle'
	s_State.Care = nil
	s_State.Contact = nil
	s_State.Demolition = nil
	m_Rides:Drop(s_State, m_Bots:Now())
	m_Armour:Drop(s_State, s_State.LeaderId, m_Bots:Now())
	s_State.Placed = {}
	s_State.Cmd = {}
end

function SquadLeaderAI:GetObjective(p_Team, p_Squad)
	local s_State = self.m_Squads[_Key(p_Team, p_Squad)]
	return s_State and s_State.Objective or nil
end

---The kit a bot should spawn with: its role in the squad (Executor/RMSpawn hands it to RealityMod).
function SquadLeaderAI:KitFor(p_PlayerId, p_Team, p_Squad)
	local s_Id, s_Team, s_Squad = m_Bots:Int(p_PlayerId), m_Bots:Int(p_Team), m_Bots:Int(p_Squad)
	if s_Squad == 0 then return nil end
	local s_State = self.m_Squads[_Key(s_Team, s_Squad)]
	if s_State ~= nil and m_Armour:IsCrew(s_State, s_Id) then return m_Armour:KitName() end
	local s_Player = PlayerManager:GetPlayerById(s_Id)
	if s_Player ~= nil and s_Player.isSquadLeader then return 'SquadLeader' end
	local s_Members = {}
	for _, l_Player in pairs(PlayerManager:GetPlayersBySquad(s_Team, s_Squad)) do
		if m_Bots:IsBot(l_Player) and not l_Player.isSquadLeader then s_Members[#s_Members + 1] = l_Player.id end
	end
	table.sort(s_Members)
	local s_Roles = self.m_Insurgency and s_Team == 1 and KIT_ROLES_C4 or KIT_ROLES
	for l_Index, l_Member in ipairs(s_Members) do
		if l_Member == s_Id then return s_Roles[l_Index] or 'Rifleman' end
	end
	return 'Rifleman'
end

function SquadLeaderAI:OnLogisticsResult(p_PlayerId, p_What, p_Ok, p_Text)
	if p_What == 'fob' or p_What == 'rally' or p_What == 'revive' or p_What == 'crates' then
		_Log(string.format('%s by %d: %s %s', tostring(p_What), m_Bots:Int(p_PlayerId), p_Ok and 'ok' or 'no', tostring(p_Text)))
	elseif p_What == 'c4' then
		local s_Id = m_Bots:Int(p_PlayerId)
		_Log(string.format('c4 by %d: %s %s', s_Id, p_Ok and 'ok' or 'no', tostring(p_Text)))
		for _, l_State in pairs(self.m_Squads) do m_Demolition:OnResult(l_State, s_Id, p_Ok, m_Bots:Now()) end
	end
end

---RealityMod's answer to a key claim, a key release or a kit change (CommanderVehicleSquads).
function SquadLeaderAI:OnVehicleSquadResult(p_PlayerId, p_What, p_Ok, p_Text)
	local s_Player = PlayerManager:GetPlayerById(m_Bots:Int(p_PlayerId))
	local s_State = s_Player ~= nil and self.m_Squads[_Key(s_Player.teamId, s_Player.squadId)] or nil
	if s_State ~= nil and m_Bots:IsBot(s_Player) then m_Armour:OnResult(s_State, p_What, p_Ok, p_Text) end
end

-- ─── the squad leader's update ──────────────────────────────────────────────

function SquadLeaderAI:_Leader(p_State, p_Alive)
	-- the engine's squad leader if it is one of the alive bots, else the lowest id, made the squad leader
	local s_Leader = nil
	for _, l_Bot in ipairs(p_Alive) do
		if l_Bot.isSquadLeader then s_Leader = l_Bot break end
	end
	if s_Leader == nil and #p_Alive > 0 then
		s_Leader = p_Alive[1]
		pcall(function() s_Leader:SetSquadLeader(true, false) end)
	end
	if s_Leader ~= nil and p_State.LeaderId ~= s_Leader.id then
		p_State.LeaderId = s_Leader.id
		p_State.Placed = {}
		p_State.LeaderCmd = nil
		if p_State.Phase == 'engage' then p_State.Phase = 'gather' end
	end
	return s_Leader
end

---The leader's heading on the move (from its last positions, else where it looks), as a unit vector.
local function _Heading(p_State, p_Leader)
	local s_Pos = m_Bots:Pos(p_Leader)
	local s_Dx, s_Dz = 0.0, 0.0
	if p_State.LastLeaderPos ~= nil then s_Dx, s_Dz = s_Pos.x - p_State.LastLeaderPos.x, s_Pos.z - p_State.LastLeaderPos.z end
	if s_Dx * s_Dx + s_Dz * s_Dz < 0.25 then
		if p_State.Heading ~= nil then return p_State.Heading[1], p_State.Heading[2] end
		local s_Forward = p_Leader.soldier.worldTransform.forward
		s_Dx, s_Dz = s_Forward.x, s_Forward.z
	end
	local s_Len = math.max(0.001, math.sqrt(s_Dx * s_Dx + s_Dz * s_Dz))
	p_State.Heading = { s_Dx / s_Len, s_Dz / s_Len }
	return s_Dx / s_Len, s_Dz / s_Len
end

---A formation slot (side, back) behind the leader in metres -> world position at the leader's height.
local function _Slot(p_LeaderPos, p_Hx, p_Hz, p_Index)
	local s_Slot = FORMATION_SLOTS[((p_Index - 1) % #FORMATION_SLOTS) + 1]
	-- right of the heading is (hz, -hx)
	return Vec3(p_LeaderPos.x + p_Hz * s_Slot[1] - p_Hx * s_Slot[2], p_LeaderPos.y, p_LeaderPos.z - p_Hx * s_Slot[1] - p_Hz * s_Slot[2])
end

function SquadLeaderAI:_Care(p_State, p_Leader, p_All, p_Alive, p_Now)
	-- one care task at a time: revive beats heal beats ammo; the carer is the medic (or a rifleman for ammo)
	local s_Care = p_State.Care
	if s_Care ~= nil then
		local s_Carer, s_Target = s_Care.Carer, s_Care.Target
		local s_CarerPos = m_Bots:Alive(s_Carer) and m_Bots:Pos(s_Carer) or nil
		local s_TargetPos = nil
		if s_Care.What == 'revive' then
			local s_Corpse = s_Target.corpse
			if s_Corpse ~= nil and s_Corpse.isManDown and not s_Corpse.isDead then s_TargetPos = s_Corpse.worldTransform.trans end
		else
			s_TargetPos = m_Bots:Alive(s_Target) and m_Bots:Pos(s_Target) or nil
		end
		local s_Over = s_CarerPos == nil or s_TargetPos == nil or p_Now - s_Care.Since > 60.0
		if not s_Over and s_Care.What == 'heal' and s_Target.soldier.health >= 90 then s_Over = true end
		if not s_Over and s_Care.What == 'resupply' and s_Care.Given then s_Over = true end
		if not s_Over and s_Care.What == 'revive' and s_Target.soldier ~= nil then s_Over = true end
		if s_Over then
			p_State.Care = nil
			p_State.Placed[s_Carer.id] = nil -- it gets a fresh position
			return
		end
		if s_CarerPos:Distance(s_TargetPos) > (s_Care.What == 'revive' and REVIVE_RANGE or CARE_RANGE) then
			if p_Now - (s_Care.Walked or -1000.0) > 6.0 then
				s_Care.Walked = p_Now
				-- on through a firefight: a medic that stops at every enemy comes too late
				m_Bots:Walk(p_State, s_Carer, s_TargetPos:Clone(), { near = CARE_NEAR, manoeuvre = true, pinned = true })
			end
		else
			m_Bots:Hold(p_State, s_Carer)
			if p_Now - (s_Care.Acted or -1000.0) >= 1.0 then
				s_Care.Acted = p_Now
				if s_Care.What == 'revive' then
					Events:Dispatch('RMCommander:Revive', s_Carer.id, s_Target.id)
				elseif s_Care.What == 'heal' then
					Events:Dispatch('RMCommander:Heal', s_Carer.id, s_Target.id)
				else
					Events:Dispatch('RMCommander:Resupply', s_Carer.id, s_Target.id)
					s_Care.Given = true
				end
			end
		end
		return
	end

	-- somebody down? (bots go man-down in the engine; RealityMod never hears, so nobody else would come)
	local s_Medic = nil
	for _, l_Bot in ipairs(p_Alive) do
		if l_Bot ~= p_Leader and _Kit(self, l_Bot):lower():find('medic') then s_Medic = l_Bot break end
	end
	if s_Medic ~= nil then
		local s_MedicPos = m_Bots:Pos(s_Medic)
		for _, l_Bot in ipairs(p_All) do
			local s_Corpse = l_Bot.corpse
			if l_Bot ~= s_Medic and l_Bot.soldier == nil and s_Corpse ~= nil and s_Corpse.isManDown and not s_Corpse.isDead then
				p_State.DownSince[l_Bot.id] = p_State.DownSince[l_Bot.id] or p_Now
				if p_Now - p_State.DownSince[l_Bot.id] >= REVIVE_WAIT and s_MedicPos:Distance(s_Corpse.worldTransform.trans) < 80.0 then
					p_State.Care = { What = 'revive', Carer = s_Medic, Target = l_Bot, Since = p_Now }
					_Log(string.format('squad %d/%d: revive %s -> %s', p_State.Team, p_State.Squad, s_Medic.name, l_Bot.name))
					return
				end
			else
				p_State.DownSince[l_Bot.id] = nil
			end
		end
		for _, l_Bot in ipairs(p_Alive) do
			if l_Bot ~= s_Medic and l_Bot.soldier.health < HURT_BELOW and s_MedicPos:Distance(m_Bots:Pos(l_Bot)) < 60.0 then
				p_State.Care = { What = 'heal', Carer = s_Medic, Target = l_Bot, Since = p_Now }
				_Log(string.format('squad %d/%d: heal %s -> %s', p_State.Team, p_State.Squad, s_Medic.name, l_Bot.name))
				return
			end
		end
	end
	-- low on ammo? a rifleman (ammo bag) goes over
	for _, l_Bot in ipairs(p_Alive) do
		if _SpareMags(l_Bot) < AMMO_LOW_MAGS then
			for _, l_Giver in ipairs(p_Alive) do
				local s_Kit = _Kit(self, l_Giver):lower()
				if l_Giver ~= l_Bot and l_Giver ~= p_Leader and s_Kit:find('rifleman') and not s_Kit:find('automatic')
					and m_Bots:Pos(l_Giver):Distance(m_Bots:Pos(l_Bot)) < 60.0 then
					p_State.Care = { What = 'resupply', Carer = l_Giver, Target = l_Bot, Since = p_Now }
					_Log(string.format('squad %d/%d: resupply %s -> %s', p_State.Team, p_State.Squad, l_Giver.name, l_Bot.name))
					return
				end
			end
		end
	end
end

function SquadLeaderAI:_Rally(p_State, p_Leader, p_Alive, p_Now)
	if p_Now - p_State.RallyAt < RALLY_COOLDOWN then return end
	local s_Pos = m_Bots:Pos(p_Leader)
	local s_Near = 0
	for _, l_Bot in ipairs(p_Alive) do
		if l_Bot ~= p_Leader and m_Bots:Pos(l_Bot):Distance(s_Pos) <= 20.0 then s_Near = s_Near + 1 end
	end
	if s_Near < 1 or m_Bots:EnemyNear(p_State.Team, s_Pos, RALLY_ENEMY_RANGE) ~= nil then return end
	p_State.RallyAt = p_Now
	Events:Dispatch('RMCommander:PlaceRally', p_Leader.id)
end

---The median of a list of numbers (0 for none).
local function _Median(p_Values)
	if #p_Values == 0 then return 0.0 end
	local s_Sorted = {}
	for l_Index, l_Value in ipairs(p_Values) do s_Sorted[l_Index] = l_Value end
	table.sort(s_Sorted)
	return s_Sorted[math.floor(#s_Sorted / 2) + 1]
end

---The alive bot (not the carer) with the smallest summed distance to the others: where the squad meets.
local function _Medoid(p_Alive, p_Carer)
	local s_Best, s_BestSum = nil, math.huge
	for _, l_A in ipairs(p_Alive) do
		if l_A ~= p_Carer then
			local s_Sum, s_Pos = 0.0, m_Bots:Pos(l_A)
			for _, l_B in ipairs(p_Alive) do
				if l_B ~= p_Carer then s_Sum = s_Sum + m_Bots:Flat(s_Pos, m_Bots:Pos(l_B)) end
			end
			if s_Sum < s_BestSum then s_Best, s_BestSum = s_Pos, s_Sum end
		end
	end
	return s_Best and s_Best:Clone() or nil
end

---Route a bot to p_Spot; again only when the spot moved 5 m or the last route is STRAGGLER_EVERY s old.
local function _WalkTo(p_State, p_Bot, p_Spot, p_Now)
	local s_Cmd = p_State.Cmd[p_Bot.id]
	if s_Cmd == nil or s_Cmd.Kind ~= 'move' or s_Cmd.Target == nil or m_Bots:Flat(s_Cmd.Target, p_Spot) > 5.0
		or p_Now - s_Cmd.At > STRAGGLER_EVERY then
		m_Bots:Walk(p_State, p_Bot, p_Spot)
	end
end

---Has this bot somewhere to go that it is not at? A routed one until fun-bots says 'done' (that is as near as the mesh
---gets), a follower while its leader is out of the range at which followers stand.
local function _Pending(p_State, p_Bot, p_Pos)
	local s_Cmd = p_State.Cmd[p_Bot.id]
	if s_Cmd == nil then return false end
	if s_Cmd.Kind == 'move' then
		return s_Cmd.Target ~= nil and m_Bots:Flat(p_Pos, s_Cmd.Target) > 3.0 and m_Bots:Status(s_Cmd.Id) ~= 'done'
	elseif s_Cmd.Kind == 'follow' then
		local s_Leader = PlayerManager:GetPlayerById(s_Cmd.Leader)
		return m_Bots:Alive(s_Leader) and m_Bots:Flat(p_Pos, m_Bots:Pos(s_Leader)) > REJOIN_RANGE
	end
	return false
end

---The stuck-member check. A member with somewhere to go that has not moved FROZEN_MOVE in FROZEN_SECONDS: a follower is
---routed to its leader over the mesh (following has no route of its own); anything else is REPORTED with its spot, once
---per spot, never respawned: killing it hid mesh defects at a ticket each. fun-bots' own check gives up a connection
---without progress after 8 s and holds the bot after 3 reroutes; this one sees what is left standing after that, and
---the members no route ever came for. A bot in a firefight or in a vehicle stands on purpose.
function SquadLeaderAI:_Frozen(p_State, p_Leader, p_Alive, p_Now)
	for _, l_Bot in ipairs(p_Alive) do
		local s_Pos = m_Bots:Pos(l_Bot)
		local s_Row = m_Bots:State(l_Bot)
		local s_Busy = s_Row ~= nil and (m_Bots:Int(s_Row.s) ~= 0 or s_Row.st == 'Attacking' or s_Row.mv == 'vehicle')
		local s_Anchor = p_State.Anchors[l_Bot.id]
		if s_Busy or not _Pending(p_State, l_Bot, s_Pos) then
			p_State.Anchors[l_Bot.id] = nil
		elseif s_Anchor == nil or m_Bots:Flat(s_Anchor.Pos, s_Pos) > FROZEN_MOVE then
			p_State.Anchors[l_Bot.id] = { Pos = s_Pos:Clone(), At = p_Now }
		elseif not s_Anchor.Reported and p_Now - s_Anchor.At > FROZEN_SECONDS then
			local s_Cmd = p_State.Cmd[l_Bot.id]
			if s_Cmd.Kind == 'follow' and not s_Anchor.Nudged then
				s_Anchor.Nudged, s_Anchor.At = true, p_Now
				local s_LeaderPos = m_Bots:Pos(p_Leader)
				_Log(string.format('squad %d/%d: %s frozen following at (%.0f,%.0f,%.0f), the leader %.0f m away: routed to it over the mesh',
					p_State.Team, p_State.Squad, l_Bot.name, s_Pos.x, s_Pos.y, s_Pos.z, m_Bots:Flat(s_Pos, s_LeaderPos)))
				m_Bots:Walk(p_State, l_Bot, s_LeaderPos:Clone())
			else
				s_Anchor.Reported = true
				local s_Status, s_Note = m_Bots:Status(s_Cmd.Id)
				local s_Text = string.format('%s frozen at (%.0f,%.0f,%.0f) for %.0f s, %s, %s way-points left, its goal %.0f m away (%s %s)',
					l_Bot.name, s_Pos.x, s_Pos.y, s_Pos.z, p_Now - s_Anchor.At, s_Cmd.Kind, s_Row and tostring(m_Bots:Int(s_Row.n)) or '?',
					m_Bots:Flat(s_Pos, s_Cmd.Target or m_Bots:Pos(p_Leader)), tostring(s_Status), tostring(s_Note))
				_Log(string.format('squad %d/%d: %s', p_State.Team, p_State.Squad, s_Text))
				_SquadReport(p_State, 'frozen', s_Text, s_Pos)
			end
		end
	end
end

---Does the squad stand in its leader's way? Followers bunch up around a leader that halts and stand still themselves:
---in a corridor one soldier wide those in front of it never move and it never passes. All of them then walk to the
---objective for JAM_FILE seconds, the first ones clear the way, and follow again.
---@return boolean true while they do
local function _Jam(p_State, p_LeaderPos, p_Members, p_Halted, p_Now)
	if p_Now < (p_State.FileUntil or 0) then return true end
	local s_Anchor = p_State.JamAnchor
	if p_Halted or s_Anchor == nil or m_Bots:Flat(s_Anchor.Pos, p_LeaderPos) > JAM_MOVE then
		p_State.JamAnchor = { Pos = p_LeaderPos:Clone(), At = p_Now }
		return false
	end
	if p_Now - s_Anchor.At < JAM_SECONDS then return false end
	local s_Close = false
	for _, l_Bot in ipairs(p_Members) do
		s_Close = s_Close or m_Bots:Pos(l_Bot):Distance(p_LeaderPos) <= JAM_RANGE
	end
	if not s_Close then return false end
	p_State.JamAnchor = nil
	p_State.FileUntil = p_Now + JAM_FILE
	_Log(string.format('squad %d/%d: in its own way at (%.0f, %.0f, %.0f), everybody walks on by himself', p_State.Team, p_State.Squad,
		p_LeaderPos.x, p_LeaderPos.y, p_LeaderPos.z))
	return true
end

---Does the leader stand in the way of another squad? A leader who halted at the end of a gangway for his stragglers kept
---four squads on it for minutes at a time.
local function _InTheWay(p_State, p_LeaderPos)
	for _, l_Player in pairs(PlayerManager:GetPlayersByTeam(p_State.Team)) do
		if l_Player.squadId ~= p_State.Squad and m_Bots:IsBot(l_Player) and m_Bots:Alive(l_Player) then
			local s_Row = m_Bots:State(l_Player)
			if s_Row ~= nil and (tonumber(s_Row.stk) or 0) >= MAKE_WAY_STUCK and m_Bots:Pos(l_Player):Distance(p_LeaderPos) <= MAKE_WAY then return true end
		end
	end
	return false
end

---The leader's pace on the move: true = halt now. p_State.WaitSince is set while it halts.
local function _Pace(p_State, p_Median, p_Now)
	if p_State.WaitSince == nil then
		if p_Median <= PACE_HALT or p_Now - (p_State.WaitedAt or -1000.0) < PACE_COOLDOWN then return false end
		p_State.WaitSince, p_State.WaitBest, p_State.WaitBestAt = p_Now, p_Median, p_Now
		return true
	end
	if p_Median < p_State.WaitBest - 2.0 then p_State.WaitBest, p_State.WaitBestAt = p_Median, p_Now end
	if p_Median <= PACE_GO then
		p_State.WaitSince = nil
		return false
	end
	if p_Now - p_State.WaitBestAt > PACE_STALL then
		p_State.WaitSince = nil
		p_State.WaitedAt = p_Now
		return false
	end
	return true
end

---One log line per TRACE_EVERY s for a moving squad: the leader and every member with its distance to the leader and
---fun-bots' state sample (st state, mv how it moves, f whom it follows, n way-points left, sp speed mode, v m/s, s whom
---it shoots at, stk stuck s). What makes a member fall behind, measured instead of guessed.
local function _Trace(p_State, p_Leader, p_Alive, p_Now, p_Target)
	if p_Now - (p_State.TracedAt or -1000.0) < TRACE_EVERY then return end
	p_State.TracedAt = p_Now
	local function _Fields(p_Bot)
		local s_Row = m_Bots:State(p_Bot)
		if s_Row == nil then return 'nostate' end
		return string.format('%s/%s f%s n%s sp%s v%.1f s%s stk%.1f', tostring(s_Row.st), tostring(s_Row.mv), tostring(s_Row.f),
			tostring(s_Row.n), tostring(s_Row.sp), tonumber(s_Row.v) or 0, tostring(s_Row.s), tonumber(s_Row.stk) or 0)
	end
	local s_LeaderPos = m_Bots:Pos(p_Leader)
	local s_Parts = {}
	for _, l_Bot in ipairs(p_Alive) do
		if l_Bot ~= p_Leader then
			s_Parts[#s_Parts + 1] = string.format('%d:%dm %s', l_Bot.id, math.floor(m_Bots:Flat(m_Bots:Pos(l_Bot), s_LeaderPos)), _Fields(l_Bot))
		end
	end
	_Log(string.format('trace %d/%d t=%.0f %s lead %d (%d, %d) obj %dm %s%s | %s', p_State.Team, p_State.Squad, p_Now,
		tostring(p_State.Phase), p_Leader.id, math.floor(s_LeaderPos.x), math.floor(s_LeaderPos.z),
		math.floor(m_Bots:Flat(s_LeaderPos, p_Target)), _Fields(p_Leader), p_State.WaitSince and ' HALT' or '',
		table.concat(s_Parts, '; ')))
end

function SquadLeaderAI:_Update(p_State, p_Now)
	local s_Objective = p_State.Objective
	local s_All, s_Alive = m_Bots:Members(p_State.Team, p_State.Squad)
	local s_Human = _HumanLeader(p_State.Team, p_State.Squad)
	if s_Human ~= nil then
		-- RealityMod's key is the human's business from now on
		p_State.Armour = nil
		if p_State.Ride ~= nil and #s_Alive > 0 and m_Rides:Update(p_State, s_Alive[1], s_Alive, nil, p_Now) then return end
		if #s_Alive > 0 then self:_HumanLed(p_State, s_Human, s_Alive, p_Now) end
		return
	elseif p_State.HumanLed then
		-- the human left the squad or gave up the lead: the bots wait for the commander AI's next objective
		p_State.HumanLed = nil
		p_State.SLOrder = nil
		p_State.Phase = 'idle'
		for _, l_Bot in ipairs(s_Alive) do m_Bots:Release(p_State, l_Bot) end
		_Log(string.format('squad %d/%d: no human squad leader any more', p_State.Team, p_State.Squad))
	end
	if #s_Alive == 0 then
		m_ContactDrill:Wiped(p_State, p_Now)
		m_Rides:Drop(p_State, p_Now)
		m_Armour:Drop(p_State, s_All[1] and s_All[1].id or nil, p_Now)
		if s_Objective ~= nil and #s_All > 0 and not p_State.Done and p_State.Phase ~= 'hold' then _Report(p_State, 'failed', 'squad wiped out') end
		if p_State.Phase ~= 'hold' then p_State.Phase = s_Objective and 'gather' or 'idle' end
		p_State.Placed = {}
		p_State.Care = nil
		p_State.LeaderCmd = nil
		return
	end
	if s_Objective == nil then return end
	local s_Leader = self:_Leader(p_State, s_Alive)
	if s_Leader == nil then return end
	local s_LeaderPos = m_Bots:Pos(s_Leader)
	local s_Target = Vec3(s_Objective.x, s_Objective.y or 0, s_Objective.z)

	local function _KitOf(p_Bot) return _Kit(self, p_Bot) end
	if m_Armour:Update(p_State, s_Objective, s_Leader, s_Alive, s_Target, _KitOf, p_Now) then
		if p_State.Armour ~= nil then _Report(p_State, 'executing', 'crews a ' .. p_State.Armour.Name) end
		return
	end
	-- a crew without the leader: the rest of the squad goes on without it
	if p_State.Armour ~= nil then
		local function _Others(p_Bots)
			local s_Others = {}
			for _, l_Bot in ipairs(p_Bots) do
				if not m_Armour:Busy(p_State, l_Bot.id) then s_Others[#s_Others + 1] = l_Bot end
			end
			return s_Others
		end
		s_All, s_Alive = _Others(s_All), _Others(s_Alive)
	end

	-- a ride before everything else: the driver keeps driving through contacts, nobody walks off while mounting
	if m_Rides:Update(p_State, s_Leader, s_Alive, p_State.Phase ~= 'hold' and s_Target or nil, p_Now) then return end

	if p_State.Phase == 'hold' then
		p_State.Contact = nil
		for _, l_Bot in ipairs(s_Alive) do m_Bots:Hold(p_State, l_Bot) end
		_Report(p_State, 'done', 'holding')
		return
	end

	-- care runs beside the phase; the carer is out of the formation while it works
	self:_Care(p_State, s_Leader, s_All, s_Alive, p_Now)
	local s_Carer = p_State.Care and p_State.Care.Carer or nil
	-- the launcher bot after enemy armour: the rest of the squad goes on without it
	local s_Hunter = m_LauncherHunt:Update(p_State, s_Alive, function(p_Bot) return p_Bot == s_Leader or p_Bot == s_Carer end, _KitOf, p_Now)
	if s_Hunter ~= nil then
		local s_Others = {}
		for _, l_Bot in ipairs(s_Alive) do
			if l_Bot ~= s_Hunter then s_Others[#s_Others + 1] = l_Bot end
		end
		s_Alive = s_Others
	end
	-- the engineer at a weapon cache, likewise
	local s_Engineer = m_Demolition:Update(p_State, s_Objective, s_Alive, function(p_Bot) return p_Bot == s_Leader or p_Bot == s_Carer end, _KitOf, p_Now)
	if s_Engineer ~= nil then
		local s_Others = {}
		for _, l_Bot in ipairs(s_Alive) do
			if l_Bot ~= s_Engineer then s_Others[#s_Others + 1] = l_Bot end
		end
		s_Alive = s_Others
	end
	self:_Frozen(p_State, s_Leader, s_Alive, p_Now)
	if m_ContactDrill:Update(p_State, s_Leader, s_Alive, s_Target, s_Carer,
		function(p_Bot) return _Kit(self, p_Bot):lower():find('automatic') ~= nil end, p_Now) then
		self:_Rally(p_State, s_Leader, s_Alive, p_Now)
		return
	end

	if p_State.Phase == 'gather' then
		p_State.GatherSince = p_State.GatherSince or p_Now
		_Trace(p_State, s_Leader, s_Alive, p_Now, s_Target)
		-- where to meet: the bot closest to all the others (the leader when the squad spawned together). A follower
		-- of a leader 200 m away never moves (fun-bots' following needs a trail): far bots are routed to the spot.
		local s_Spot = _Medoid(s_Alive, s_Carer)
		if s_Spot == nil then s_Spot = s_LeaderPos end
		if m_Bots:Flat(s_LeaderPos, s_Spot) > GATHER_RANGE * 0.5 then
			_WalkTo(p_State, s_Leader, s_Spot, p_Now)
		else
			m_Bots:Hold(p_State, s_Leader)
		end
		local s_Together = true
		local s_Distances = {}
		for _, l_Bot in ipairs(s_Alive) do
			if l_Bot ~= s_Leader and l_Bot ~= s_Carer then
				local s_Distance = m_Bots:Flat(m_Bots:Pos(l_Bot), s_LeaderPos)
				s_Distances[#s_Distances + 1] = s_Distance
				if s_Distance <= FOLLOW_RANGE then
					m_Bots:Follow(p_State, l_Bot, s_Leader)
				elseif m_Bots:Flat(m_Bots:Pos(l_Bot), s_Spot) > GATHER_RANGE * 0.5 then
					_WalkTo(p_State, l_Bot, s_Spot, p_Now)
				else
					m_Bots:Hold(p_State, l_Bot)
				end
				if s_Distance > GATHER_RANGE then s_Together = false end
			end
		end
		local s_Median = _Median(s_Distances)
		local s_Waited = p_Now - p_State.GatherSince
		if s_Together or _InTheWay(p_State, s_LeaderPos) or (s_Waited > GATHER_WAIT and s_Median <= GATHER_RANGE) or s_Waited > GATHER_MAX
			or m_Bots:Flat(s_LeaderPos, s_Target) < ARRIVE * 3 then
			p_State.Phase = 'move'
			p_State.LeaderCmd = nil
			_Log(string.format('squad %d/%d: moving out, %d with %s, objective %d m', p_State.Team, p_State.Squad, #s_Alive,
				s_Leader.name, math.floor(m_Bots:Flat(s_LeaderPos, s_Target))))
		end
		return
	end

	if p_State.Phase == 'move' then
		if m_Bots:Flat(s_LeaderPos, s_Target) <= ARRIVE or s_Objective.kind == 'regroup' then
			p_State.Phase = 'engage'
			p_State.Placed = {}
			p_State.LastPlace = -1000.0
			m_Bots:Hold(p_State, s_Leader)
			_Log(string.format('squad %d/%d: at the objective (%s), %d alive', p_State.Team, p_State.Squad, tostring(s_Objective.ref or s_Objective.kind), #s_Alive))
			if s_Objective.kind == 'fob' then
				Events:Dispatch('RMCommander:DropCrates', s_Leader.id)
				Events:Dispatch('RMCommander:PlaceFob', s_Leader.id)
			end
			return
		end
		_Trace(p_State, s_Leader, s_Alive, p_Now, s_Target)
		-- The members: on the leader's trail (fun-bots' following: they walk where it walked, at its pace), or in a
		-- wedge (MOVE_FORMATION). One that fell far behind is routed to the leader and joins the trail again there.
		local s_Distances = {}
		if MOVE_FORMATION == 'wedge' then
			if p_Now - (p_State.FormedAt or -1000.0) >= FORMATION_EVERY then
				p_State.FormedAt = p_Now
				local s_Hx, s_Hz = _Heading(p_State, s_Leader)
				-- where the leader will be at the next update: a slot there keeps the members walking instead of
				-- arriving, holding and falling a little further behind every cycle
				local s_Ahead = s_LeaderPos
				if p_State.LastLeaderPos ~= nil then
					s_Ahead = Vec3(s_LeaderPos.x * 2 - p_State.LastLeaderPos.x, s_LeaderPos.y, s_LeaderPos.z * 2 - p_State.LastLeaderPos.z)
				end
				p_State.LastLeaderPos = s_LeaderPos:Clone()
				local s_Index = 0
				for _, l_Bot in ipairs(s_Alive) do
					if l_Bot ~= s_Leader and l_Bot ~= s_Carer then
						s_Index = s_Index + 1
						local s_Slot = _Slot(s_Ahead, s_Hx, s_Hz, s_Index)
						local s_Here = m_Bots:Pos(l_Bot)
						local s_MemberCmd = p_State.Cmd[l_Bot.id]
						if m_Bots:Flat(s_Here, s_Slot) > FORMATION_LOST or m_Bots:Flat(s_Here, s_LeaderPos) > REGROUP_SPREAD then
							if s_MemberCmd == nil or s_MemberCmd.Direct or p_Now - s_MemberCmd.At > STRAGGLER_EVERY then
								m_Bots:Walk(p_State, l_Bot, s_LeaderPos:Clone())
							end
						elseif s_MemberCmd == nil or not s_MemberCmd.Direct or s_MemberCmd.Target == nil
							or m_Bots:Flat(s_MemberCmd.Target, s_Slot) > 2.0 then
							m_Bots:Form(p_State, l_Bot, s_Slot)
						end
					end
				end
			end
		end
		local s_Members = {}
		for _, l_Bot in ipairs(s_Alive) do
			if l_Bot ~= s_Leader and l_Bot ~= s_Carer then s_Members[#s_Members + 1] = l_Bot end
		end
		local s_LeaderRow = m_Bots:State(s_Leader)
		local s_Fighting = s_LeaderRow ~= nil and (m_Bots:Int(s_LeaderRow.s) ~= 0 or s_LeaderRow.st == 'Attacking')
		local s_File = _Jam(p_State, s_LeaderPos, s_Members, p_State.WaitSince ~= nil or s_Fighting, p_Now)
		for _, l_Bot in ipairs(s_Alive) do
			if l_Bot ~= s_Leader and l_Bot ~= s_Carer then
				local s_Distance = m_Bots:Flat(m_Bots:Pos(l_Bot), s_LeaderPos)
				s_Distances[#s_Distances + 1] = s_Distance
				if s_File and s_Distance <= FOLLOW_RANGE then
					_WalkTo(p_State, l_Bot, s_Target, p_Now)
				elseif MOVE_FORMATION ~= 'wedge' then
					local s_MemberCmd = p_State.Cmd[l_Bot.id]
					local s_Row = m_Bots:State(l_Bot)
					-- a follower standing still away from the leader (fun-bots: no trail left to walk)
					local s_StuckFollower = s_MemberCmd ~= nil and s_MemberCmd.Kind == 'follow' and s_Row ~= nil
						and (tonumber(s_Row.v) or 0) < 0.5 and s_Distance > REJOIN_RANGE
					if s_Distance > REGROUP_SPREAD or s_StuckFollower then
						-- routed to where the leader is now; again when it moved 10 m on or every STRAGGLER_EVERY s
						if s_MemberCmd == nil or s_MemberCmd.Kind ~= 'move' or s_MemberCmd.Target == nil
							or m_Bots:Flat(s_MemberCmd.Target, s_LeaderPos) > 10.0 or p_Now - s_MemberCmd.At > STRAGGLER_EVERY then
							m_Bots:Walk(p_State, l_Bot, s_LeaderPos:Clone())
						end
					elseif s_Distance < REJOIN_RANGE or s_MemberCmd == nil or s_MemberCmd.Kind ~= 'move' then
						m_Bots:Follow(p_State, l_Bot, s_Leader)
					end
				end
			end
		end
		-- Pacing by the median member distance: halt above PACE_HALT, walk on at PACE_GO, or when the squad has
		-- not closed in by 2 m for PACE_STALL s (then no halt for PACE_COOLDOWN: a stuck squad still gets there).
		local s_Halt = _Pace(p_State, _Median(s_Distances), p_Now)
		if s_Halt and _InTheWay(p_State, s_LeaderPos) then
			s_Halt, p_State.WaitSince, p_State.WaitedAt = false, nil, p_Now
		end
		if s_Halt then
			m_Bots:Hold(p_State, s_Leader)
			p_State.LeaderCmd = nil
			self:_Rally(p_State, s_Leader, s_Alive, p_Now)
			return
		end
		-- The leader walks: fun-bots routes it, reroutes it around stuck connections and says when it is done or
		-- gave up. A fresh route every LEADER_REISSUE s, or at once when the last one ended short of the objective.
		local s_Status = m_Bots:Status(p_State.LeaderCmd)
		local s_Cmd = p_State.Cmd[s_Leader.id]
		local s_Due = p_State.LeaderCmd == nil or s_Cmd == nil or s_Cmd.Id ~= p_State.LeaderCmd or p_Now - s_Cmd.At > LEADER_REISSUE
			or s_Status == 'done' or s_Status == 'failed'
		if s_Due then
			if s_Status == 'failed' then
				p_State.LeaderFails = (p_State.LeaderFails or 0) + 1
				if p_State.LeaderFails >= LEADER_FAILS then
					local _, s_Note = m_Bots:Status(p_State.LeaderCmd)
					_Log(string.format('squad %d/%d: the leader cannot get there (%s), holding', p_State.Team, p_State.Squad, tostring(s_Note)))
					_Report(p_State, 'failed', 'no way to the objective: ' .. tostring(s_Note))
					p_State.Phase = 'hold'
					return
				end
			elseif s_Status ~= nil then
				p_State.LeaderFails = 0
			end
			p_State.LeaderCmd = m_Bots:Walk(p_State, s_Leader, s_Target)
			_Report(p_State, 'executing', string.format('%s leads %d', s_Leader.name, #s_Alive))
		end
		self:_Rally(p_State, s_Leader, s_Alive, p_Now)
		return
	end

	if p_State.Phase == 'engage' then
		local s_Radius = s_Objective.kind == 'attack' and SPREAD_ATTACK or SPREAD_DEFEND
		if s_Objective.kind == 'attack' and s_Objective.radius then s_Radius = math.min(SPREAD_ATTACK, s_Objective.radius * 0.5) end
		if p_Now - p_State.LastPlace > REPLAN_MEMBERS then
			p_State.LastPlace = p_Now
			local s_Index = 0
			for _, l_Bot in ipairs(s_Alive) do
				if l_Bot ~= s_Leader and l_Bot ~= s_Carer then
					s_Index = s_Index + 1
					local s_Spot = _Ring(s_Target, s_Radius, #s_Alive - 1, s_Index)
					local s_Cover = s_Objective.kind ~= 'attack' and s_Objective.threat or nil
					if s_Cover ~= nil then
						-- defending: towards the enemy, and into the cover there (fun-bots looks for it around the spot)
						local s_D = math.max(1.0, m_Bots:Flat(s_Target, s_Cover))
						s_Spot = Vec3(s_Spot.x + (s_Cover.x - s_Target.x) / s_D * COVER_FORWARD, s_Spot.y, s_Spot.z + (s_Cover.z - s_Target.z) / s_D * COVER_FORWARD)
					end
					local s_Away = s_Cover ~= nil and s_Radius + COVER_SEARCH or s_Radius * 1.5
					if p_State.Placed[l_Bot.id] == nil or m_Bots:Pos(l_Bot):Distance(s_Spot) > s_Away then
						m_Bots:Walk(p_State, l_Bot, s_Spot, { cover = s_Cover })
						p_State.Placed[l_Bot.id] = s_Spot
					end
				end
			end
			if m_Bots:Flat(s_LeaderPos, s_Target) > ARRIVE * 2 then
				m_Bots:Walk(p_State, s_Leader, s_Target)
			else
				m_Bots:Hold(p_State, s_Leader)
			end
		end
		if not p_State.Done then
			p_State.Done = true
			_Report(p_State, 'done', string.format('%s at %s with %d', s_Leader.name, tostring(s_Objective.ref or 'the objective'), #s_Alive))
		end
		self:_Rally(p_State, s_Leader, s_Alive, p_Now)
		return
	end
end

function SquadLeaderAI:OnUpdate()
	local s_Now = m_Bots:Now()
	if s_Now < self.m_Next then return end
	self.m_Next = s_Now + TICK
	-- squads led by a human get a state too (their bots follow the human)
	for _, l_Player in pairs(PlayerManager:GetPlayers()) do
		if l_Player.isSquadLeader and l_Player.squadId ~= 0 and not m_Bots:IsBot(l_Player) then
			_State(self, l_Player.teamId, l_Player.squadId)
		end
	end
	for _, l_State in pairs(self.m_Squads) do
		local s_Ok, s_Error = pcall(self._Update, self, l_State, s_Now)
		if not s_Ok then print(LOG .. 'ERROR squad ' .. l_State.Team .. '/' .. l_State.Squad .. ': ' .. tostring(s_Error)) end
	end
	-- a line per squad every STATUS_EVERY s: phase, leader, where it is, how far the members are from it
	if s_Now - (self.m_LastReport or -1000.0) > STATUS_EVERY then
		self.m_LastReport = s_Now
		m_Bots:Prune(120.0, self.m_Squads)
		for _, l_State in pairs(self.m_Squads) do
			if l_State.Objective ~= nil then
				local s_All, s_Alive = m_Bots:Members(l_State.Team, l_State.Squad)
				local s_Leader = l_State.LeaderId and PlayerManager:GetPlayerById(l_State.LeaderId) or nil
				local s_Where = s_Leader and m_Bots:Alive(s_Leader) and m_Bots:Pos(s_Leader) or nil
				local s_Spread = '-'
				if s_Where ~= nil then
					local s_Max = 0
					for _, l_Bot in ipairs(s_Alive) do s_Max = math.max(s_Max, m_Bots:Flat(m_Bots:Pos(l_Bot), s_Where)) end
					s_Spread = tostring(math.floor(s_Max))
				end
				_Log(string.format('squad %d/%d %s %s -> (%d, %d) %d/%d alive, leader %s at %s, farthest member %s m',
					l_State.Team, l_State.Squad, tostring(l_State.Phase), tostring(l_State.Objective.kind),
					math.floor(l_State.Objective.x), math.floor(l_State.Objective.z), #s_Alive, #s_All,
					s_Leader and s_Leader.name or '-',
					s_Where and string.format('(%d, %d, %d)', math.floor(s_Where.x), math.floor(s_Where.y), math.floor(s_Where.z)) or '-',
					s_Spread))
			end
		end
	end
end

---For the status line: phases of the squads of a team.
function SquadLeaderAI:Summary(p_Team)
	local s_Parts = {}
	for _, l_State in pairs(self.m_Squads) do
		if l_State.Team == p_Team and l_State.Objective ~= nil then
			s_Parts[#s_Parts + 1] = string.format('%d:%s/%s', l_State.Squad, l_State.Objective.kind, l_State.Phase)
		end
	end
	table.sort(s_Parts)
	return table.concat(s_Parts, ' ')
end

if g_SquadLeaderAI == nil then
	---@type SquadLeaderAI
	g_SquadLeaderAI = SquadLeaderAI()
end

return g_SquadLeaderAI
