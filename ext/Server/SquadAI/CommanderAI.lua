---@class CommanderAI
---@overload fun():CommanderAI
CommanderAI = class('CommanderAI')

-- The commander of a team that has no human commander: plans the Advance & Secure lane from RealityMod's own
-- state (RMCommander:RMState, once a second) and gives the squads their objectives.
--
--   PreGame            everybody holds in main (RM teleports humans back; bots would wander into the enemy
--                      main and die to the out-of-bounds timer)
--   InGame             the lane: the flag the team can attack now (active for it, not its own) gets most
--                      squads; the own flag the enemy can attack gets the defenders; with enough squads one
--                      runs logistics: a FOB between the defended and the attacked flag, built from supplies
--                      carried from main
--   after the round    hold
--   Insurgency         no flags: SquadAI/Insurgency says what the squads do (search and destroy caches, guard them);
--                      logistics and armour as above, towards the cache
--   Skirmish           flags in a lane, like Advance & Secure
--
-- Orders go through the database (RMCommander:AutoOrder -> bridge -> bot_order -> executor), so the browser
-- shows the AI's plan like a human's; the executor hands an automatic order to the SquadLeaderAI. A human
-- order for a team (seen as a non-auto order) silences the AI for that team for HUMAN_YIELD seconds.
--
-- Ported from the version inside fun-bots (SquadAI/legacy/CommanderAI.lua): squads and positions come from the
-- engine's players (SquadAI/Bots.lua), time is game time.

local m_Bots = require('SquadAI/Bots')
local m_SquadLeaderAI = require('SquadAI/SquadLeaderAI')
local m_Armour = require('SquadAI/Armour')
local m_Insurgency = require('SquadAI/Insurgency')
local m_Demolition = require('SquadAI/Demolition')
local m_Logger = {
	Write = function(_, p_Text) print('[CommanderAI] ' .. tostring(p_Text)) end,
	Error = function(_, p_Text) print('[CommanderAI] ERROR ' .. tostring(p_Text)) end,
}
local m_Utilities = { GetTime = function() return m_Bots:Now() end }

local PLAN_INTERVAL = 8.0     -- seconds between plans
local HUMAN_YIELD = 150.0     -- seconds the AI stays out of a team after a human order
local REISSUE = 240.0         -- seconds after which a squad's standing objective is sent again (respawned bots)
local ATTACK_SHARE = 0.6      -- share of the squads that attack
local FOB_BEHIND = 140.0      -- metres behind the attacked flag (towards the defended one) for a FOB
local FOB_MIN_SQUADS = 4      -- squads needed before one runs logistics
local FOB_MIN_BOTS = 3        -- alive bots a logistics squad needs
local FOB_BUILD = 120.0       -- seconds a squad stays at a FOB it placed, at most (RealityMod builds while it is there)
local SUPPLY_RANGE = 65.0     -- metres from a main spawn point: the leader loads supplies there (RealityMod: 70)
local SUPPLY_TIME = 660.0     -- seconds they last (RealityMod: 12 minutes)
local ARMOUR_MIN_SQUADS = 3   -- squads needed before one becomes an armour crew
local ARMOUR_MIN_BOTS = 4      -- bots (dead or alive) a squad needs for that: a crew of three and somebody on foot
local NO_ROAD = 600.0         -- seconds a flag is no objective for armour after a crew found no road to it
local ARMOUR_SQUADS = 2       -- armour crews per team at most (one key each: the IFV and the tank)
-- RealityMod's VehicleIconType of what a Crewman crews: IFV, tank. The other keys are aircraft (no bot flies them here).
local ARMOUR_ICONS = { [7] = 2, [14] = 1 } -- tanks first

local function _FlagKey(p_Team, p_Flag) return string.format('%d:%s', p_Team, tostring(p_Flag)) end

function CommanderAI:__init()
	self.m_State = nil
	self.m_StateAt = -1000.0
	self.m_Human = { [1] = -1000.0, [2] = -1000.0 }
	self.m_Next = 0.0
	self.m_Plan = {}        -- "team:squad" -> { kind, x, y, z, ref, at }
	self.m_Enabled = true
	Events:Subscribe('RMCommander:RMState', self, self.OnRMState)
	Events:Subscribe('RMCommander:Order', self, self.OnOrder)
	Events:Subscribe('RMCommander:SquadReport', self, self.OnSquadReport)
	self.m_Supplied = {}    -- player id -> last time at a main base since its last FOB: it has crates to drop
	self.m_FobUntil = {}    -- "team:squad" -> until: builds the FOB it placed
	Events:Subscribe('RMCommander:LogisticsResult', self, self.OnLogisticsResult)
	self.m_NoRoad = {}      -- "team:flag" -> until: a crew found no road there
	self.m_Support = {}     -- "team:squad" -> until (a defending squad sent to support a contact)
	Events:Subscribe('UpdateManager:Update', self, function(p_Self, p_DeltaTime, p_Pass)
		if p_Pass == UpdatePass.UpdatePass_PostFrame then p_Self:OnEngineUpdate(p_DeltaTime) end
	end)
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_Plan, p_Self.m_Supplied, p_Self.m_FobUntil, p_Self.m_State = {}, {}, {}, nil; p_Self.m_NoRoad = {} end)
end

function CommanderAI:OnRMState(p_State)
	self.m_State = p_State
	self.m_StateAt = m_Utilities:GetTime()
	m_Insurgency:OnState(p_State)
end

---Kits of the players as RealityMod reports them (playerId -> kit name).
function CommanderAI:Kits()
	return self.m_State and self.m_State.kits or {}
end

function CommanderAI:OnOrder(p_Order)
	if p_Order == nil or p_Order.auto then return end
	local s_Team = math.tointeger(tonumber(p_Order.team) or 0) or 0
	if s_Team == 1 or s_Team == 2 then
		if m_Utilities:GetTime() - self.m_Human[s_Team] > HUMAN_YIELD then
			m_Logger:Write('team ' .. s_Team .. ': a human commander gives orders, the AI stands back')
		end
		self.m_Human[s_Team] = m_Utilities:GetTime()
	end
end

local SUPPORT_RANGE = 220.0   -- metres: a defending squad this close to a contact goes to help
local SUPPORT_TIME = 90.0     -- seconds it stays on that before the plan takes it back

---A squad leader reports: on 'contact' the nearest defending squad of the team within SUPPORT_RANGE that is
---not busy itself attacks the contact position for SUPPORT_TIME (mutual support between squads); on 'no-road' its flag is
---no objective for armour for NO_ROAD seconds.
function CommanderAI:OnSquadReport(p_Team, p_Squad, p_Kind, p_Text, p_X, p_Y, p_Z)
	if p_Kind == 'no-road' then
		local s_Plan = self.m_Plan[string.format('%d:%d', p_Team, p_Squad)]
		if s_Plan ~= nil and s_Plan.armour ~= nil then self.m_NoRoad[_FlagKey(p_Team, s_Plan.ref)] = m_Utilities:GetTime() + NO_ROAD end
		return
	end
	if p_Kind ~= 'contact' or not self.m_Enabled then return end
	local s_Team = math.tointeger(tonumber(p_Team) or 0) or 0
	local s_Squad = math.tointeger(tonumber(p_Squad) or 0) or 0
	if (s_Team ~= 1 and s_Team ~= 2) or p_X == nil then return end
	local s_Now = m_Utilities:GetTime()
	if s_Now - self.m_Human[s_Team] <= HUMAN_YIELD then return end
	local s_Best, s_BestDistance = nil, SUPPORT_RANGE
	for l_Key, l_Plan in pairs(self.m_Plan) do
		local s_PlanTeam, s_PlanSquad = l_Key:match('^(%d+):(%d+)$')
		s_PlanTeam, s_PlanSquad = tonumber(s_PlanTeam), tonumber(s_PlanSquad)
		if s_PlanTeam == s_Team and s_PlanSquad ~= s_Squad and l_Plan.kind == 'defend' and l_Plan.armour == nil and (self.m_Support[l_Key] or 0) < s_Now then
			local _, s_Alive = m_Bots:Members(s_Team, s_PlanSquad)
			local s_Leader = s_Alive[1]
			if s_Leader ~= nil then
				local s_Pos = m_Bots:Pos(s_Leader)
				local s_D = math.sqrt((s_Pos.x - p_X) ^ 2 + (s_Pos.z - p_Z) ^ 2)
				if s_D < s_BestDistance then s_Best, s_BestDistance = l_Key, s_D end
			end
		end
	end
	if s_Best == nil then return end
	local s_SupportSquad = tonumber(s_Best:match(':(%d+)$'))
	self.m_Support[s_Best] = s_Now + SUPPORT_TIME
	self.m_Plan[s_Best] = nil -- so _Assign sends it
	self:_Assign(s_Team, s_SupportSquad, 'attack', p_X, p_Y, p_Z, 'support ' .. tostring(s_Squad), s_Now)
	m_Logger:Write(string.format('team %d: squad %d supports squad %d in contact %d m away', s_Team, s_SupportSquad, s_Squad, math.floor(s_BestDistance)))
end

-- ─── the lane ───────────────────────────────────────────────────────────────

local function _Num(p_V) return math.tointeger(tonumber(p_V) or 0) or 0 end

---The flags in lane order, from team 1's end to team 2's end (next pointers), plus a map by id.
local function _Lane(p_Flags)
	local s_ById, s_Pointed = {}, {}
	for _, l_Flag in ipairs(p_Flags) do
		s_ById[_Num(l_Flag.id)] = l_Flag
		for _, l_Next in ipairs(l_Flag.next or {}) do s_Pointed[_Num(l_Next)] = true end
	end
	local s_Order = {}
	local s_Cur = nil
	for _, l_Flag in ipairs(p_Flags) do
		if not s_Pointed[_Num(l_Flag.id)] then s_Cur = l_Flag break end
	end
	local s_Seen = {}
	while s_Cur ~= nil and not s_Seen[_Num(s_Cur.id)] do
		s_Seen[_Num(s_Cur.id)] = true
		s_Order[#s_Order + 1] = s_Cur
		local s_NextId = s_Cur.next and s_Cur.next[1]
		s_Cur = s_NextId and s_ById[_Num(s_NextId)] or nil
	end
	for _, l_Flag in ipairs(p_Flags) do
		if not s_Seen[_Num(l_Flag.id)] then s_Order[#s_Order + 1] = l_Flag end
	end
	return s_Order
end

---What a team should attack and defend right now.
---@return table|nil attack flag, table|nil defend flag
local function _Targets(p_Team, p_Lane)
	local s_Enemy = p_Team == 1 and 2 or 1
	local s_Attack, s_Defend = nil, nil
	for _, l_Flag in ipairs(p_Lane) do
		local s_Owner = _Num(l_Flag.owner)
		local s_ActiveMe = p_Team == 1 and l_Flag.active1 or l_Flag.active2
		local s_ActiveEnemy = s_Enemy == 1 and l_Flag.active1 or l_Flag.active2
		if s_Attack == nil and s_Owner ~= p_Team and s_ActiveMe then s_Attack = l_Flag end
		if s_Owner == p_Team and s_ActiveEnemy then s_Defend = l_Flag end
	end
	if s_Defend == nil then
		-- no own flag under threat: the own flag nearest the front (last own flag in lane order from our side)
		local s_Own = {}
		for _, l_Flag in ipairs(p_Lane) do if _Num(l_Flag.owner) == p_Team then s_Own[#s_Own + 1] = l_Flag end end
		if #s_Own > 0 then s_Defend = p_Team == 1 and s_Own[#s_Own] or s_Own[1] end
	end
	return s_Attack, s_Defend
end

local function _Squads(p_Team)
	return m_Bots:Squads(p_Team)
end

local function _Base(p_State, p_Team)
	for _, l_Base in ipairs(p_State.bases or {}) do
		if _Num(l_Base.team) == p_Team then return l_Base end
	end
	return nil
end

-- ─── planning ───────────────────────────────────────────────────────────────

---The vehicle keys of a team as RealityMod publishes them: { name, squad (0 = free), icon }.
local function _Keys(p_State, p_Team)
	local s_List = {}
	for _, l_Key in ipairs((p_State and p_State.keys) or {}) do
		if _Num(l_Key.team) == p_Team then s_List[#s_List + 1] = l_Key end
	end
	return s_List
end

---Which squads crew armour and in what: a squad already holding a key keeps it; otherwise the last squads
---(highest ids, before logistics) take the free armour keys, tanks first. Needs ARMOUR_MIN_SQUADS squads so infantry
---remains. A squad with men near such a vehicle comes first (after a while they are the ones who came back at the base),
---and one with fewer than ARMOUR_MIN_BOTS bots gets none: the one-man last squad held the tank's key in three rounds of
---four, and nobody ever drove it. Returns squadId -> vehicle name.
---@param p_Size? fun(p_Squad: integer): integer its bots
---@param p_Near? fun(p_Squad: integer, p_Name: string): integer how many of them could crew such a vehicle now
function CommanderAI._ArmourPlan(p_Keys, p_Squads, p_LogisticsSquad, p_Size, p_Near)
	local s_Plan, s_Count = {}, 0
	-- one crew from three squads, two from five: infantry must remain the larger part
	local s_Cap = math.min(ARMOUR_SQUADS, math.max(0, (#p_Squads - 1) // 2))
	local s_IsSquad = {}
	for _, l_Squad in ipairs(p_Squads) do s_IsSquad[l_Squad] = true end
	for _, l_Key in ipairs(p_Keys) do
		local s_Holder = _Num(l_Key.squad)
		if s_Holder > 0 and s_IsSquad[s_Holder] and s_Plan[s_Holder] == nil and s_Count < s_Cap then
			s_Plan[s_Holder] = l_Key.name
			s_Count = s_Count + 1
		end
	end
	if #p_Squads < ARMOUR_MIN_SQUADS then return s_Plan end
	local s_Free = {}
	for _, l_Key in ipairs(p_Keys) do
		if _Num(l_Key.squad) == 0 and ARMOUR_ICONS[_Num(l_Key.icon)] ~= nil then s_Free[#s_Free + 1] = l_Key end
	end
	-- tanks first, then by name: the same key every time
	table.sort(s_Free, function(p_A, p_B)
		local s_A, s_B = ARMOUR_ICONS[_Num(p_A.icon)], ARMOUR_ICONS[_Num(p_B.icon)]
		if s_A ~= s_B then return s_A < s_B end
		return tostring(p_A.name) < tostring(p_B.name)
	end)
	local s_Candidates = {}
	for l_Index = #p_Squads, 1, -1 do
		local s_Squad = p_Squads[l_Index]
		if s_Squad ~= p_LogisticsSquad and s_Plan[s_Squad] == nil and (p_Size == nil or p_Size(s_Squad) >= ARMOUR_MIN_BOTS) then s_Candidates[#s_Candidates + 1] = s_Squad end
	end
	for _, l_Key in ipairs(s_Free) do
		if s_Count >= s_Cap or #s_Candidates == 0 then break end
		local s_Index, s_Most = 1, 1
		for l_Index, l_Squad in ipairs(s_Candidates) do
			local s_Near = p_Near ~= nil and p_Near(l_Squad, l_Key.name) or 0
			if s_Near > s_Most then s_Index, s_Most = l_Index, s_Near end
		end
		s_Plan[table.remove(s_Candidates, s_Index)] = l_Key.name
		s_Count = s_Count + 1
	end
	return s_Plan
end

function CommanderAI:_Assign(p_Team, p_Squad, p_Kind, p_X, p_Y, p_Z, p_Ref, p_Now, p_Armour, p_Threat, p_Cache)
	-- a squad with a human squad leader takes that human's orders (SL markers), not the AI's
	if m_SquadLeaderAI:IsHumanLed(p_Team, p_Squad) then return end
	local s_Key = p_Team .. ':' .. p_Squad
	local s_Old = self.m_Plan[s_Key]
	if s_Old ~= nil and s_Old.kind == p_Kind and math.abs(s_Old.x - p_X) < 3 and math.abs(s_Old.z - p_Z) < 3
		and s_Old.armour == p_Armour and s_Old.cache == p_Cache and p_Now - s_Old.at < REISSUE then
		return
	end
	self.m_Plan[s_Key] = { kind = p_Kind, x = p_X, y = p_Y, z = p_Z, ref = p_Ref, at = p_Now, armour = p_Armour, cache = p_Cache }
	-- the squad leader AI gets it at once; the database copy (for the browser and the status flow) follows
	m_SquadLeaderAI:SetObjective(p_Team, p_Squad, { kind = p_Kind, x = p_X, y = p_Y, z = p_Z, ref = p_Ref, armour = p_Armour, cache = p_Cache,
		threat = p_Threat and { x = p_Threat.x, y = p_Threat.y, z = p_Threat.z } or nil })
	Events:Dispatch('RMCommander:AutoOrder', {
		team = p_Team, targetKind = 'squad', targetId = p_Squad,
		kind = (p_Kind == 'fob') and 'defend' or p_Kind, x = p_X, y = p_Y, z = p_Z,
		targetRef = (p_Kind == 'fob') and ('FOB ' .. tostring(p_Ref)) or tostring(p_Ref or ''),
	})
end

---RealityMod's answers to the squad leaders: crates are used up by a FOB, and a placed FOB wants its squad to stay.
function CommanderAI:OnLogisticsResult(p_PlayerId, p_What, p_Ok, p_Text)
	local s_Id = m_Bots:Int(p_PlayerId)
	if p_What == 'crates' then
		self.m_Supplied[s_Id] = nil
	elseif p_What == 'fob' then
		local s_Player = PlayerManager:GetPlayerById(s_Id)
		if s_Player == nil then return end
		local s_Building = p_Ok and tostring(p_Text):find('building', 1, true) ~= nil
		self.m_FobUntil[m_Bots:Int(s_Player.teamId) .. ':' .. m_Bots:Int(s_Player.squadId)] = s_Building and m_Utilities:GetTime() + FOB_BUILD or nil
	end
end

---The squad to build a FOB: the last one with FOB_MIN_BOTS alive whose leader has supplies (it was at a main base
---since its last FOB: RealityMod refuses the crates otherwise). nil: none.
function CommanderAI:_LogisticsSquad(p_Team, p_Squads, p_Now)
	local s_Mains = {}
	for _, l_Base in ipairs(self.m_State.bases or {}) do
		if _Num(l_Base.team) == p_Team then s_Mains[#s_Mains + 1] = l_Base end
	end
	local s_Best = nil
	for _, l_Squad in ipairs(p_Squads) do
		local _, s_Alive = m_Bots:Members(p_Team, l_Squad)
		for _, l_Bot in ipairs(s_Alive) do
			if l_Bot.isSquadLeader then
				local s_Pos = m_Bots:Pos(l_Bot)
				for _, l_Main in ipairs(s_Mains) do
					if m_Bots:Flat(s_Pos, l_Main) <= SUPPLY_RANGE then self.m_Supplied[l_Bot.id] = p_Now end
				end
				local s_Old = self.m_Plan[p_Team .. ':' .. l_Squad]
				if p_Now - (self.m_Supplied[l_Bot.id] or -1000.0) < SUPPLY_TIME and (#s_Alive >= FOB_MIN_BOTS or (s_Old ~= nil and s_Old.kind == 'fob')) then s_Best = l_Squad end
			end
		end
	end
	return s_Best
end

---The squads' tasks in Insurgency: squad -> SquadAI/Insurgency's objective.
function CommanderAI:_PlanInsurgency(p_Team, p_Squads, p_Base, p_Now)
	local s_Kits = self:Kits()
	local function here(p_Squad)
		local _, s_Alive = m_Bots:Members(p_Team, p_Squad)
		return s_Alive[1] ~= nil and m_Bots:Pos(s_Alive[1]) or nil
	end
	-- the dead count too: they come back with the kit
	local function c4(p_Squad)
		for _, l_Bot in ipairs((m_Bots:Members(p_Team, p_Squad))) do
			if m_Demolition:HasC4(s_Kits[l_Bot.id] or s_Kits[tostring(l_Bot.id)]) then return true end
		end
		return false
	end
	return m_Insurgency:Plan(p_Team, p_Squads, here, c4, p_Base, _Base(self.m_State, p_Team == 1 and 2 or 1), p_Now)
end

function CommanderAI:_PlanTeam(p_Team, p_Now)
	local s_State = self.m_State
	local s_Round = s_State.round and tostring(s_State.round.state) or ''
	local s_Squads = _Squads(p_Team)
	if #s_Squads == 0 then return end
	local s_Base = _Base(s_State, p_Team)

	if s_Round ~= 'InGame' then
		-- hold in main (PreGame) or where they are (after the round)
		for _, l_Squad in ipairs(s_Squads) do
			local s_X, s_Y, s_Z = 0, 0, 0
			if s_Base ~= nil then s_X, s_Y, s_Z = s_Base.x, s_Base.y, s_Base.z end
			self:_Assign(p_Team, l_Squad, 'hold', s_X, s_Y, s_Z, s_Round, p_Now)
		end
		return
	end

	local s_Lane = _Lane(s_State.flags or {})
	local s_Attack, s_Defend = _Targets(p_Team, s_Lane)
	local s_Insurgency, s_Search = {}, nil
	if m_Insurgency:IsActive(s_State) then
		s_Insurgency = self:_PlanInsurgency(p_Team, s_Squads, s_Base, p_Now)
		-- for the logistics and the armour: from the main base to the cache the team has found, or the cache it guards
		local s_Cache = m_Insurgency:Cache(p_Team)
		local s_Row = s_Cache ~= nil and { name = 'cache ' .. s_Cache.id, x = s_Cache.x, y = s_Cache.y, z = s_Cache.z } or nil
		-- nothing found yet: armour goes along with the first squad's search
		local s_First = s_Insurgency[s_Squads[1]]
		if s_Row == nil and s_First ~= nil then s_Search = { name = s_First.ref, x = s_First.x, y = s_First.y, z = s_First.z } end
		if p_Team == 1 then s_Attack, s_Defend = s_Row, s_Base else s_Attack, s_Defend = nil, s_Row end
	end
	-- where the enemy comes from: the flag it holds next to ours, else its main base
	local s_Threat = s_Attack or _Base(s_State, p_Team == 1 and 2 or 1)
	local s_Count = #s_Squads
	local s_Attackers = s_Attack and math.max(1, math.floor(s_Count * ATTACK_SHARE + 0.5)) or 0
	if s_Attack and s_Defend and s_Count >= 2 then s_Attackers = math.min(s_Attackers, s_Count - 1) end
	local s_Logistics = (s_State.hasFobs ~= false and s_Count >= FOB_MIN_SQUADS and s_Attack ~= nil and s_Defend ~= nil) and 1 or 0
	-- a FOB only where none of ours stands already near the front
	if s_Logistics == 1 then
		for _, l_Fob in ipairs(s_State.fobs or {}) do
			if _Num(l_Fob.team) == p_Team and s_Attack ~= nil
				and math.sqrt((l_Fob.x - s_Attack.x) ^ 2 + (l_Fob.z - s_Attack.z) ^ 2) < FOB_BEHIND * 1.6 then
				s_Logistics = 0
			end
		end
	end

	local s_LogisticsSquad = self:_LogisticsSquad(p_Team, s_Squads, p_Now)
	if s_Logistics == 0 then s_LogisticsSquad = nil end

	-- armour crews: the last squads take the team's keys (tanks first) and attack mounted
	local s_Armour = CommanderAI._ArmourPlan(_Keys(s_State, p_Team), s_Squads, s_LogisticsSquad,
		function(p_Squad) return #(m_Bots:Members(p_Team, p_Squad)) end,
		function(p_Squad, p_Name) return m_Armour:Near(p_Team, p_Squad, p_Name, p_Now) end)
	local function road(p_Flag) return p_Flag ~= nil and (self.m_NoRoad[_FlagKey(p_Team, p_Flag.name)] or 0) <= p_Now and p_Flag or nil end
	local s_Mounted = road(s_Attack) or road(s_Search) or road(s_Defend) -- none: the crews go as infantry
	local s_Index = 0
	for _, l_Squad in ipairs(s_Squads) do
		s_Index = s_Index + 1
		if (self.m_FobUntil[p_Team .. ':' .. l_Squad] or 0) > p_Now then
			-- builds the FOB it placed: leaving now leaves a radio nobody can spawn at
		elseif (self.m_Support[p_Team .. ':' .. l_Squad] or 0) > p_Now then
			-- on a support task: the plan leaves it alone until that runs out
		elseif s_Armour[l_Squad] ~= nil and s_Mounted ~= nil then
			self:_Assign(p_Team, l_Squad, s_Mounted ~= s_Defend and 'attack' or 'defend', s_Mounted.x, s_Mounted.y, s_Mounted.z, s_Mounted.name, p_Now, s_Armour[l_Squad])
		elseif l_Squad == s_LogisticsSquad then
			-- logistics. The FOB site lies on the line defend -> attack, FOB_BEHIND short of the attack
			local s_Dx, s_Dz = s_Attack.x - s_Defend.x, s_Attack.z - s_Defend.z
			local s_Len = math.max(1.0, math.sqrt(s_Dx * s_Dx + s_Dz * s_Dz))
			local s_Back = math.min(s_Len * 0.5, FOB_BEHIND)
			local s_X = s_Attack.x - s_Dx / s_Len * s_Back
			local s_Z = s_Attack.z - s_Dz / s_Len * s_Back
			local s_Y = (s_Attack.y + s_Defend.y) / 2 -- the ground is found on the way (route end + raycast)
			self:_Assign(p_Team, l_Squad, 'fob', s_X, s_Y, s_Z, s_Attack.name, p_Now)
		elseif s_Insurgency[l_Squad] ~= nil then
			local s_Task = s_Insurgency[l_Squad]
			self:_Assign(p_Team, l_Squad, s_Task.kind, s_Task.x, s_Task.y, s_Task.z, s_Task.ref, p_Now, nil, s_Task.threat, s_Task.cache)
		elseif s_Attack ~= nil and s_Index <= s_Attackers then
			self:_Assign(p_Team, l_Squad, 'attack', s_Attack.x, s_Attack.y, s_Attack.z, s_Attack.name, p_Now)
		elseif s_Defend ~= nil then
			self:_Assign(p_Team, l_Squad, 'defend', s_Defend.x, s_Defend.y, s_Defend.z, s_Defend.name, p_Now, nil, s_Threat)
		elseif s_Attack ~= nil then
			self:_Assign(p_Team, l_Squad, 'attack', s_Attack.x, s_Attack.y, s_Attack.z, s_Attack.name, p_Now)
		elseif s_Base ~= nil then
			self:_Assign(p_Team, l_Squad, 'defend', s_Base.x, s_Base.y, s_Base.z, s_Base.name, p_Now)
		end
	end
end

function CommanderAI:OnEngineUpdate(p_DeltaTime)
	local s_Now = m_Utilities:GetTime()
	if s_Now < self.m_Next or not self.m_Enabled then return end
	self.m_Next = s_Now + PLAN_INTERVAL
	if self.m_State == nil or s_Now - self.m_StateAt > 5.0 then return end
	for l_Team = 1, 2 do
		if s_Now - self.m_Human[l_Team] > HUMAN_YIELD then
			local s_Ok, s_Error = pcall(self._PlanTeam, self, l_Team, s_Now)
			if not s_Ok then m_Logger:Error('team ' .. l_Team .. ': ' .. tostring(s_Error)) end
		end
	end
end

if g_CommanderAI == nil then
	---@type CommanderAI
	g_CommanderAI = CommanderAI()
end

return g_CommanderAI
