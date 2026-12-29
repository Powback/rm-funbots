---@class StockConquest
---@overload fun():StockConquest
StockConquest = class('StockConquest')

-- The AI commander without RealityMod: on a normal Conquest round this gives it the flags in the shape RealityMod
-- publishes (RMCommander:RMState), so squads and strategies can be worked on with nothing but fun-bots and this mod.
--
-- The flags are put in a row from team 1's base to team 2's. Each team can attack the first flag on its way that is not
-- its own, like on RealityMod's lanes. As soon as RealityMod publishes its own state, this one stays out of it.
--
-- The state goes straight to the CommanderAI, not out as an event: RMSpawn and rm-commander would take it for
-- RealityMod's, and nobody would answer their requests to spawn a bot.

local m_Bots = require('SquadAI/Bots')
local m_CommanderAI = require('SquadAI/CommanderAI')

local INTERVAL = 1.0
local HEADQUARTERS = 1 -- capturableType of a base, it can't be captured
local REALITYMOD_GONE = 5.0 -- seconds without a state from RealityMod

function StockConquest:__init()
	self.m_Next = 0.0
	self.m_RealityModAt = -1000.0
	self.m_FlagCount = 0
	Events:Subscribe('RMCommander:RMState', self, function(p_Self) p_Self.m_RealityModAt = m_Bots:Now() end)
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_FlagCount = 0 end)
	Events:Subscribe('UpdateManager:Update', self, self.OnUpdate)
end

---@return table flags, table bases
local function _ReadPoints()
	local s_Flags, s_Bases = {}, {}
	local s_Iterator = EntityManager:GetIterator('ServerCapturePointEntity')
	local s_Entity = s_Iterator:Next()
	while s_Entity ~= nil do
		local s_Point = CapturePointEntity(s_Entity)
		local s_Position = s_Point.transform.trans
		local s_Row = { name = s_Point.name, x = s_Position.x, y = s_Position.y, z = s_Position.z }
		if CapturePointEntityData(s_Point.data).capturableType == HEADQUARTERS then
			s_Row.team = s_Point.team
			s_Bases[#s_Bases + 1] = s_Row
		else
			s_Row.owner = s_Point.isControlled and s_Point.team or 0
			s_Flags[#s_Flags + 1] = s_Row
		end
		s_Entity = s_Iterator:Next()
	end
	return s_Flags, s_Bases
end

---Puts the flags in a row from team 1's base to team 2's and says who can attack which.
---@param p_Flags table
---@param p_Bases table
---@return table|nil state nil when a team has no base (Assault modes: flags and bases of one team only)
function StockConquest._State(p_Flags, p_Bases)
	local s_Base = {}
	for _, l_Base in ipairs(p_Bases) do s_Base[l_Base.team] = s_Base[l_Base.team] or l_Base end
	local s_From, s_To = s_Base[1], s_Base[2]
	if #p_Flags == 0 or (s_From == nil and s_To == nil) then return nil end

	local function along(p_Flag)
		local function distance(p_Point) return math.sqrt((p_Flag.x - p_Point.x) ^ 2 + (p_Flag.z - p_Point.z) ^ 2) end
		return (s_From ~= nil and distance(s_From) or 0.0) - (s_To ~= nil and distance(s_To) or 0.0)
	end
	-- the name settles a tie: the engine lists the flags in any order
	table.sort(p_Flags, function(p_A, p_B)
		local s_A, s_B = along(p_A), along(p_B)
		if s_A ~= s_B then return s_A < s_B end
		return p_A.name < p_B.name
	end)

	for l_Index, l_Flag in ipairs(p_Flags) do
		l_Flag.id = l_Index
		l_Flag.next = { p_Flags[l_Index + 1] and l_Index + 1 }
		l_Flag.active1, l_Flag.active2 = false, false
	end
	for l_Index = 1, #p_Flags do
		if p_Flags[l_Index].owner ~= 1 then p_Flags[l_Index].active1 = true break end
	end
	for l_Index = #p_Flags, 1, -1 do
		if p_Flags[l_Index].owner ~= 2 then p_Flags[l_Index].active2 = true break end
	end
	return { flags = p_Flags, bases = p_Bases, round = { state = 'InGame' }, hasFobs = false }
end

---@param p_DeltaTime number
---@param p_Pass UpdatePass|integer
function StockConquest:OnUpdate(p_DeltaTime, p_Pass)
	local s_Now = m_Bots:Now()
	if p_Pass ~= UpdatePass.UpdatePass_PostFrame or s_Now < self.m_Next then return end
	self.m_Next = s_Now + INTERVAL
	if s_Now - self.m_RealityModAt < REALITYMOD_GONE then return end

	local s_State = StockConquest._State(_ReadPoints())
	if s_State == nil then
		if self.m_FlagCount ~= -1 then
			self.m_FlagCount = -1
			print('[StockConquest] no flags with a base on each side, the AI commander has no plan for this round')
		end
		return
	end
	if self.m_FlagCount ~= #s_State.flags then
		self.m_FlagCount = #s_State.flags
		print('[StockConquest] no RealityMod: the AI commander plans with the ' .. self.m_FlagCount .. ' flags of this round')
	end
	m_CommanderAI:OnRMState(s_State)
end

if g_StockConquest == nil then
	---@type StockConquest
	g_StockConquest = StockConquest()
end

return g_StockConquest
