---@class RMFunBotsUtilities
---@overload fun():RMFunBotsUtilities
RMFunBotsUtilities = class('RMFunBotsUtilities')

function RMFunBotsUtilities:__init()
end

-- =============================================
-- Vector Utilities
-- =============================================

---Calculate distance between two Vec3 positions (2D, ignoring Y)
---@param p_Pos1 Vec3
---@param p_Pos2 Vec3
---@return number
function RMFunBotsUtilities:Distance2D(p_Pos1, p_Pos2)
	local dx = p_Pos1.x - p_Pos2.x
	local dz = p_Pos1.z - p_Pos2.z
	return math.sqrt(dx * dx + dz * dz)
end

---Calculate distance between two Vec3 positions (3D)
---@param p_Pos1 Vec3
---@param p_Pos2 Vec3
---@return number
function RMFunBotsUtilities:Distance3D(p_Pos1, p_Pos2)
	return p_Pos1:Distance(p_Pos2)
end

---Get direction vector from one position to another (normalized)
---@param p_From Vec3
---@param p_To Vec3
---@return Vec3
function RMFunBotsUtilities:GetDirection(p_From, p_To)
	local dx = p_To.x - p_From.x
	local dy = p_To.y - p_From.y
	local dz = p_To.z - p_From.z
	local length = math.sqrt(dx * dx + dy * dy + dz * dz)

	if length < 0.001 then
		return Vec3(0, 0, 1) -- Default forward
	end

	return Vec3(dx / length, dy / length, dz / length)
end

---Rotate a vector around the Y axis
---@param p_Vector Vec3
---@param p_Angle number Angle in radians
---@return Vec3
function RMFunBotsUtilities:RotateY(p_Vector, p_Angle)
	local cos = math.cos(p_Angle)
	local sin = math.sin(p_Angle)
	return Vec3(
		p_Vector.x * cos - p_Vector.z * sin,
		p_Vector.y,
		p_Vector.x * sin + p_Vector.z * cos
	)
end

---Lerp between two positions
---@param p_From Vec3
---@param p_To Vec3
---@param p_T number (0-1)
---@return Vec3
function RMFunBotsUtilities:Lerp(p_From, p_To, p_T)
	return Vec3(
		p_From.x + (p_To.x - p_From.x) * p_T,
		p_From.y + (p_To.y - p_From.y) * p_T,
		p_From.z + (p_To.z - p_From.z) * p_T
	)
end

-- =============================================
-- Bot Utilities
-- =============================================

---Check if a player is a FunBots bot
---@param p_Player Player
---@return boolean
function RMFunBotsUtilities:IsBot(p_Player)
	if not p_Player then
		return false
	end

	-- Try to get BotManager
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if s_Success and s_BotManager and s_BotManager.GetBotByName then
		local s_Bot = s_BotManager:GetBotByName(p_Player.name)
		return s_Bot ~= nil
	end

	return false
end

---Get the Bot object for a player
---@param p_Player Player
---@return Bot|nil
function RMFunBotsUtilities:GetBot(p_Player)
	if not p_Player then
		return nil
	end

	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if s_Success and s_BotManager and s_BotManager.GetBotByName then
		return s_BotManager:GetBotByName(p_Player.name)
	end

	return nil
end

---Get all bots on a team
---@param p_TeamId integer
---@return Bot[]
function RMFunBotsUtilities:GetBotsOnTeam(p_TeamId)
	local s_Bots = {}

	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return s_Bots
	end

	local s_Players = PlayerManager:GetPlayersByTeam(p_TeamId)
	if not s_Players then
		return s_Bots
	end

	for _, l_Player in ipairs(s_Players) do
		local s_Bot = s_BotManager:GetBotByName(l_Player.name)
		if s_Bot then
			s_Bots[#s_Bots + 1] = s_Bot
		end
	end

	return s_Bots
end

---Get all bots in a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function RMFunBotsUtilities:GetBotsInSquad(p_TeamId, p_SquadId)
	local s_Bots = {}

	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return s_Bots
	end

	local s_Players = PlayerManager:GetPlayersBySquad(p_TeamId, p_SquadId)
	if not s_Players then
		return s_Bots
	end

	for _, l_Player in ipairs(s_Players) do
		local s_Bot = s_BotManager:GetBotByName(l_Player.name)
		if s_Bot then
			s_Bots[#s_Bots + 1] = s_Bot
		end
	end

	return s_Bots
end

-- =============================================
-- Squad Utilities
-- =============================================

---Get the human squad leader of a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Player|nil
function RMFunBotsUtilities:GetHumanSquadLeader(p_TeamId, p_SquadId)
	local s_SquadLeader = PlayerManager:GetSquadLeader(p_TeamId, p_SquadId)

	if s_SquadLeader and not self:IsBot(s_SquadLeader) then
		return s_SquadLeader
	end

	return nil
end

---Count humans in a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return integer
function RMFunBotsUtilities:CountHumansInSquad(p_TeamId, p_SquadId)
	local s_Count = 0
	local s_Players = PlayerManager:GetPlayersBySquad(p_TeamId, p_SquadId)

	if not s_Players then
		return 0
	end

	for _, l_Player in ipairs(s_Players) do
		if not self:IsBot(l_Player) then
			s_Count = s_Count + 1
		end
	end

	return s_Count
end

---Count bots in a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return integer
function RMFunBotsUtilities:CountBotsInSquad(p_TeamId, p_SquadId)
	local s_Count = 0
	local s_Players = PlayerManager:GetPlayersBySquad(p_TeamId, p_SquadId)

	if not s_Players then
		return 0
	end

	for _, l_Player in ipairs(s_Players) do
		if self:IsBot(l_Player) then
			s_Count = s_Count + 1
		end
	end

	return s_Count
end

-- =============================================
-- Table Utilities
-- =============================================

---Shuffle a table in place
---@param p_Table table
function RMFunBotsUtilities:Shuffle(p_Table)
	for i = #p_Table, 2, -1 do
		local j = MathUtils:GetRandomInt(1, i)
		p_Table[i], p_Table[j] = p_Table[j], p_Table[i]
	end
end

---Get a random element from a table
---@param p_Table table
---@return any
function RMFunBotsUtilities:RandomElement(p_Table)
	if #p_Table == 0 then
		return nil
	end
	return p_Table[MathUtils:GetRandomInt(1, #p_Table)]
end

---Weighted random selection
---@param p_Weights table<any, number> Table of item -> weight
---@return any Selected item
function RMFunBotsUtilities:WeightedRandom(p_Weights)
	local s_TotalWeight = 0
	for _, l_Weight in pairs(p_Weights) do
		s_TotalWeight = s_TotalWeight + l_Weight
	end

	if s_TotalWeight <= 0 then
		return nil
	end

	local s_Random = MathUtils:GetRandomInt(1, math.floor(s_TotalWeight))
	local s_CurrentWeight = 0

	for l_Item, l_Weight in pairs(p_Weights) do
		s_CurrentWeight = s_CurrentWeight + l_Weight
		if s_Random <= s_CurrentWeight then
			return l_Item
		end
	end

	-- Fallback
	for l_Item, _ in pairs(p_Weights) do
		return l_Item
	end

	return nil
end

---Deep copy a table
---@param p_Table table
---@return table
function RMFunBotsUtilities:DeepCopy(p_Table)
	if type(p_Table) ~= "table" then
		return p_Table
	end

	local s_Copy = {}
	for l_Key, l_Value in pairs(p_Table) do
		s_Copy[self:DeepCopy(l_Key)] = self:DeepCopy(l_Value)
	end

	return s_Copy
end

-- =============================================
-- Timer Utilities
-- =============================================

---Simple cooldown tracker
---@class CooldownTracker
local CooldownTracker = {
	m_Cooldowns = {}
}

---Check if cooldown has expired
---@param p_Key string
---@param p_CooldownMs number Cooldown in milliseconds
---@return boolean
function CooldownTracker:IsReady(p_Key, p_CooldownMs)
	local s_LastTime = self.m_Cooldowns[p_Key] or 0
	local s_CurrentTime = SharedUtils:GetTimeMS()
	return (s_CurrentTime - s_LastTime) >= p_CooldownMs
end

---Reset the cooldown timer
---@param p_Key string
function CooldownTracker:Reset(p_Key)
	self.m_Cooldowns[p_Key] = SharedUtils:GetTimeMS()
end

---Check and reset if ready
---@param p_Key string
---@param p_CooldownMs number
---@return boolean
function CooldownTracker:CheckAndReset(p_Key, p_CooldownMs)
	if self:IsReady(p_Key, p_CooldownMs) then
		self:Reset(p_Key)
		return true
	end
	return false
end

-- Export cooldown tracker
RMFunBotsUtilities.Cooldowns = CooldownTracker

-- =============================================
-- Formation Utilities
-- =============================================

---Get formation positions for a squad
---@param p_CenterPos Vec3
---@param p_Direction Vec3 Forward direction
---@param p_Formation string "wedge", "line", "column", "diamond", "staggered"
---@param p_Count integer Number of positions
---@param p_Spacing number Spacing between members
---@return Vec3[]
function RMFunBotsUtilities:GetFormationPositions(p_CenterPos, p_Direction, p_Formation, p_Count, p_Spacing)
	local s_Positions = {}
	local s_Right = Vec3(-p_Direction.z, 0, p_Direction.x)
	local s_Spacing = p_Spacing or 5

	if p_Formation == "column" or p_Formation == "file" then
		-- Single file behind leader
		for i = 1, p_Count do
			s_Positions[i] = Vec3(
				p_CenterPos.x - p_Direction.x * (i - 1) * s_Spacing,
				p_CenterPos.y,
				p_CenterPos.z - p_Direction.z * (i - 1) * s_Spacing
			)
		end

	elseif p_Formation == "line" then
		-- Line abreast
		local s_TotalWidth = (p_Count - 1) * s_Spacing
		local s_StartX = -s_TotalWidth / 2
		for i = 1, p_Count do
			local s_Offset = s_StartX + (i - 1) * s_Spacing
			s_Positions[i] = Vec3(
				p_CenterPos.x + s_Right.x * s_Offset,
				p_CenterPos.y,
				p_CenterPos.z + s_Right.z * s_Offset
			)
		end

	elseif p_Formation == "wedge" then
		-- V formation
		s_Positions[1] = p_CenterPos -- Point
		for i = 2, p_Count do
			local s_Row = math.ceil((i - 1) / 2)
			local s_Side = ((i - 1) % 2 == 0) and 1 or -1
			s_Positions[i] = Vec3(
				p_CenterPos.x - p_Direction.x * s_Row * s_Spacing + s_Right.x * s_Side * s_Row * s_Spacing * 0.7,
				p_CenterPos.y,
				p_CenterPos.z - p_Direction.z * s_Row * s_Spacing + s_Right.z * s_Side * s_Row * s_Spacing * 0.7
			)
		end

	elseif p_Formation == "diamond" then
		-- Diamond formation
		local s_Offsets = {
			Vec3(0, 0, 0),                    -- Point
			Vec3(-s_Spacing, 0, -s_Spacing),  -- Left
			Vec3(s_Spacing, 0, -s_Spacing),   -- Right
			Vec3(0, 0, -s_Spacing * 2),       -- Rear
		}
		for i = 1, math.min(p_Count, #s_Offsets) do
			s_Positions[i] = Vec3(
				p_CenterPos.x + p_Direction.x * s_Offsets[i].z + s_Right.x * s_Offsets[i].x,
				p_CenterPos.y,
				p_CenterPos.z + p_Direction.z * s_Offsets[i].z + s_Right.z * s_Offsets[i].x
			)
		end
		-- Additional members form second diamond behind
		for i = 5, p_Count do
			local s_Row = math.floor((i - 1) / 4)
			local s_Idx = ((i - 1) % 4) + 1
			s_Positions[i] = Vec3(
				p_CenterPos.x + p_Direction.x * (s_Offsets[s_Idx].z - s_Row * s_Spacing * 2) + s_Right.x * s_Offsets[s_Idx].x,
				p_CenterPos.y,
				p_CenterPos.z + p_Direction.z * (s_Offsets[s_Idx].z - s_Row * s_Spacing * 2) + s_Right.z * s_Offsets[s_Idx].x
			)
		end

	elseif p_Formation == "staggered" then
		-- Staggered column
		for i = 1, p_Count do
			local s_Row = math.ceil(i / 2) - 1
			local s_Side = (i % 2 == 0) and 1 or -1
			s_Positions[i] = Vec3(
				p_CenterPos.x - p_Direction.x * s_Row * s_Spacing + s_Right.x * s_Side * s_Spacing * 0.5,
				p_CenterPos.y,
				p_CenterPos.z - p_Direction.z * s_Row * s_Spacing + s_Right.z * s_Side * s_Spacing * 0.5
			)
		end

	else
		-- Default: cluster
		for i = 1, p_Count do
			s_Positions[i] = Vec3(
				p_CenterPos.x + (math.random() - 0.5) * s_Spacing * 2,
				p_CenterPos.y,
				p_CenterPos.z + (math.random() - 0.5) * s_Spacing * 2
			)
		end
	end

	return s_Positions
end

-- =============================================
-- Threat Assessment Utilities
-- =============================================

---Get threat direction from damage events
---@param p_Bot Bot
---@return Vec3|nil
function RMFunBotsUtilities:GetThreatDirection(p_Bot)
	if p_Bot.m_LastDamageDirection then
		return p_Bot.m_LastDamageDirection
	end

	if p_Bot.m_Target and p_Bot.m_Player and p_Bot.m_Player.soldier then
		local s_BotPos = p_Bot.m_Player.soldier.worldTransform.trans
		local s_TargetPos = nil

		if p_Bot.m_Target.soldier then
			s_TargetPos = p_Bot.m_Target.soldier.worldTransform.trans
		end

		if s_TargetPos then
			return self:GetDirection(s_BotPos, s_TargetPos)
		end
	end

	return nil
end

---Count enemies near position
---@param p_TeamId integer Team to count enemies of
---@param p_Position Vec3
---@param p_Radius number
---@return integer
function RMFunBotsUtilities:CountEnemiesNearPosition(p_TeamId, p_Position, p_Radius)
	local s_Count = 0
	local s_Players = PlayerManager:GetPlayers()

	for _, l_Player in ipairs(s_Players) do
		if l_Player and l_Player.soldier and l_Player.teamId ~= p_TeamId then
			local s_Distance = p_Position:Distance(l_Player.soldier.worldTransform.trans)
			if s_Distance <= p_Radius then
				s_Count = s_Count + 1
			end
		end
	end

	return s_Count
end

---Get closest enemy to position
---@param p_TeamId integer Team to find enemies of
---@param p_Position Vec3
---@param p_MaxRange number|nil
---@return Player|nil, number|nil
function RMFunBotsUtilities:GetClosestEnemy(p_TeamId, p_Position, p_MaxRange)
	local s_ClosestEnemy = nil
	local s_ClosestDistance = p_MaxRange or math.huge
	local s_Players = PlayerManager:GetPlayers()

	for _, l_Player in ipairs(s_Players) do
		if l_Player and l_Player.soldier and l_Player.teamId ~= p_TeamId then
			local s_Distance = p_Position:Distance(l_Player.soldier.worldTransform.trans)
			if s_Distance < s_ClosestDistance then
				s_ClosestDistance = s_Distance
				s_ClosestEnemy = l_Player
			end
		end
	end

	return s_ClosestEnemy, s_ClosestDistance
end

-- =============================================
-- Line of Sight Utilities
-- =============================================

---Check if there's line of sight between two positions
---@param p_From Vec3
---@param p_To Vec3
---@return boolean
function RMFunBotsUtilities:HasLineOfSight(p_From, p_To)
	-- Use raycast if available
	local s_Hit = RaycastManager:Raycast(p_From, p_To, RayCastFlags.DontCheckWater | RayCastFlags.DontCheckCharacter)
	return s_Hit == nil
end

---Check if position is visible from another position (with head offset)
---@param p_FromPos Vec3
---@param p_ToPos Vec3
---@param p_HeadOffset number|nil
---@return boolean
function RMFunBotsUtilities:CanSeePosition(p_FromPos, p_ToPos, p_HeadOffset)
	local s_HeadOffset = p_HeadOffset or 1.6 -- Default eye height
	local s_From = Vec3(p_FromPos.x, p_FromPos.y + s_HeadOffset, p_FromPos.z)
	local s_To = Vec3(p_ToPos.x, p_ToPos.y + s_HeadOffset, p_ToPos.z)

	return self:HasLineOfSight(s_From, s_To)
end

-- Singleton
if g_RMFunBotsUtilities == nil then
	---@type RMFunBotsUtilities
	g_RMFunBotsUtilities = RMFunBotsUtilities()
end

return g_RMFunBotsUtilities
