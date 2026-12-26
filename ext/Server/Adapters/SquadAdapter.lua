---@class SquadAdapter
---@overload fun():SquadAdapter
SquadAdapter = class('SquadAdapter')

---@type Logger
local m_Logger = Logger("SquadAdapter", true)

-- RM Manager references (lazy loaded)
local m_ServerSquadManager = nil
local m_ServerSLMarkerManager = nil

-- RM Squad type constants
local SquadTypes = {
	INFANTRY = "INFANTRY",
	IFV = "IFV",
	TANK = "TANK",
	ANTIAIR = "ANTIAIR",
	SCOUT_HELI = "SCOUT_HELI",
	TRANSPORT_HELI = "TRANSPORT_HELI",
	CAS_HELI = "CAS_HELI",
	CAS_JET = "CAS_JET"
}

-- Marker types
local MarkerType = {
	SquadLeaderAttack = 1,
	SquadLeaderObserve = 2,
	SquadLeaderMove = 3,
	SquadLeaderDefend = 4,
	SquadLeaderBuild = 5,
	SquadLeaderDemolish = 6,
	DeleteMarker = 30
}

function SquadAdapter:__init()
	self:RegisterVars()
end

function SquadAdapter:RegisterVars()
	self.m_Initialized = false
	self.m_BotSquads = {}           -- Track which squads have bots
	self.m_SquadObjectives = {}     -- Track squad-level objectives
	self.m_SquadMarkers = {}        -- Cache of SL markers per squad
	self.m_MaxBotsPerSquad = 7      -- Max bots per squad (leave room for human SL)
	self.m_MaxSquadsWithBots = 4    -- Max squads to populate with bots per team
end

function SquadAdapter:Initialize()
	m_Logger:Write("SquadAdapter initializing...")

	self:LoadRMManagers()

	-- Subscribe to RM events
	self:SubscribeToEvents()

	m_Logger:Write("SquadAdapter initialized")
end

function SquadAdapter:LoadRMManagers()
	-- Try to load RM's ServerSquadManager
	local s_Success, s_Result = pcall(function()
		return require('__shared/Utils/Library'):Get('ServerSquadManager')
	end)

	if s_Success and s_Result then
		m_ServerSquadManager = s_Result
	else
		if g_ServerSquadManager then
			m_ServerSquadManager = g_ServerSquadManager
		end
	end

	-- Try to load RM's ServerSLMarkerManager
	s_Success, s_Result = pcall(function()
		return require('__shared/Utils/Library'):Get('ServerSLMarkerManager')
	end)

	if s_Success and s_Result then
		m_ServerSLMarkerManager = s_Result
	else
		if g_ServerSLMarkerManager then
			m_ServerSLMarkerManager = g_ServerSLMarkerManager
		end
	end

	self.m_Initialized = (m_ServerSquadManager ~= nil)

	m_Logger:Write("Loaded RM managers - ServerSquadManager: " .. tostring(m_ServerSquadManager ~= nil) ..
		", ServerSLMarkerManager: " .. tostring(m_ServerSLMarkerManager ~= nil))
end

function SquadAdapter:SubscribeToEvents()
	-- Listen for SL marker updates
	Events:Subscribe('SquadManager:UpdateSquadMarker', self, self.OnSquadMarkerUpdated)

	-- Listen for squad changes
	Events:Subscribe('Player:SquadChange', self, self.OnPlayerSquadChange)
end

function SquadAdapter:Cleanup()
	m_Logger:Write("SquadAdapter cleaning up...")
	self.m_BotSquads = {}
	self.m_SquadObjectives = {}
	self.m_SquadMarkers = {}
end

function SquadAdapter:OnLevelLoaded(p_LevelName, p_GameMode)
	m_Logger:Write("Level loaded - refreshing squad data")
	self:LoadRMManagers()
	self.m_BotSquads = {}
	self.m_SquadObjectives = {}
	self.m_SquadMarkers = {}
end

function SquadAdapter:OnLevelDestroy()
	self.m_BotSquads = {}
	self.m_SquadObjectives = {}
	self.m_SquadMarkers = {}
end

-- =============================================
-- Event Handlers
-- =============================================

---Handle SL marker updates from RealityMod
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@param p_MarkerPosition Vec3|nil
---@param p_MarkerType integer|nil
function SquadAdapter:OnSquadMarkerUpdated(p_TeamId, p_SquadId, p_MarkerPosition, p_MarkerType)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)

	if p_MarkerPosition then
		self.m_SquadMarkers[s_SquadKey] = {
			position = p_MarkerPosition,
			type = p_MarkerType or MarkerType.SquadLeaderMove,
			timestamp = SharedUtils:GetTimeMS()
		}

		m_Logger:Write("Squad marker updated for " .. s_SquadKey .. " - type: " .. tostring(p_MarkerType))

		-- Update squad objective based on marker
		self:UpdateSquadObjectiveFromMarker(p_TeamId, p_SquadId, p_MarkerPosition, p_MarkerType)
	else
		-- Marker cleared
		self.m_SquadMarkers[s_SquadKey] = nil
		self.m_SquadObjectives[s_SquadKey] = nil
	end
end

---Handle player squad changes
---@param p_Player Player
function SquadAdapter:OnPlayerSquadChange(p_Player)
	-- Could be used to rebalance bots when humans join/leave squads
end

-- =============================================
-- Squad Selection for Bots
-- =============================================

---Get squad for a bot to join
---Called by FunBots' BotSpawner:_GetSquadToJoin hook
---@param p_TeamId TeamId|integer
---@return SquadId|integer|nil
function SquadAdapter:GetSquadToJoin(p_TeamId)
	if not self.m_Initialized then
		return nil -- Let FunBots handle it
	end

	-- Find the best squad for a new bot
	local s_SquadId = self:FindBestSquadForBot(p_TeamId)

	if s_SquadId then
		m_Logger:Write("Selected squad " .. tostring(s_SquadId) .. " for new bot on team " .. tostring(p_TeamId))
	end

	return s_SquadId
end

---Find the best squad for a new bot to join
---@param p_TeamId TeamId|integer
---@return SquadId|integer|nil
function SquadAdapter:FindBestSquadForBot(p_TeamId)
	-- Strategy:
	-- 1. Prefer squads that have human players (to support them)
	-- 2. Don't overcrowd any single squad
	-- 3. Prefer infantry squads over vehicle squads for basic bots
	-- 4. Fill squads evenly

	local s_BestSquad = nil
	local s_BestScore = -1

	-- Check all possible squads
	local s_MaxSquads = 9 -- RM typically uses up to 9 squads

	for l_SquadId = 1, s_MaxSquads do
		local s_Score = self:ScoreSquadForBot(p_TeamId, l_SquadId)

		if s_Score > s_BestScore then
			s_BestScore = s_Score
			s_BestSquad = l_SquadId
		end
	end

	return s_BestSquad
end

---Score a squad for bot placement (higher = better)
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return number Score
function SquadAdapter:ScoreSquadForBot(p_TeamId, p_SquadId)
	local s_Score = 0
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)

	-- Get current squad info
	local s_Players = PlayerManager:GetPlayersBySquad(p_TeamId, p_SquadId)
	local s_PlayerCount = s_Players and #s_Players or 0

	-- Check if squad is full
	local s_MaxSquadSize = 8 -- RM max
	if s_PlayerCount >= s_MaxSquadSize then
		return -1 -- Can't join full squad
	end

	-- Count humans vs bots in this squad
	local s_HumanCount = 0
	local s_BotCount = 0

	if s_Players then
		for _, l_Player in ipairs(s_Players) do
			-- Check if player is a bot (FunBots marks bots somehow)
			-- For now we'll use a heuristic - check if player has input
			if l_Player and l_Player.input == nil then
				s_BotCount = s_BotCount + 1
			else
				-- Check if it's a controlled bot
				local s_IsBot = self:IsPlayerBot(l_Player)
				if s_IsBot then
					s_BotCount = s_BotCount + 1
				else
					s_HumanCount = s_HumanCount + 1
				end
			end
		end
	end

	-- Check bot limits for this squad
	local s_BotSquadInfo = self.m_BotSquads[s_SquadKey] or { botCount = 0 }
	if s_BotSquadInfo.botCount >= self.m_MaxBotsPerSquad then
		return -1 -- Already have enough bots in this squad
	end

	-- Prefer squads with humans (bots support humans)
	if s_HumanCount > 0 then
		s_Score = s_Score + 100

		-- More points for squads with human SL (follows their orders)
		local s_SquadLeader = PlayerManager:GetSquadLeader(p_TeamId, p_SquadId)
		if s_SquadLeader and not self:IsPlayerBot(s_SquadLeader) then
			s_Score = s_Score + 50
		end
	end

	-- Fill a squad before opening the next: Project Reality squads are full squads (up to 8). The fuller a started
	-- squad that still has room, the better; an empty one only gets bots when every started one is full.
	if s_PlayerCount > 0 then
		s_Score = s_Score + 30 + s_PlayerCount * 10
	end

	-- Slight preference for infantry squads
	local s_SquadType = self:GetSquadType(p_TeamId, p_SquadId)
	if s_SquadType == SquadTypes.INFANTRY or s_SquadType == "INF" then
		s_Score = s_Score + 20
	end

	-- Prefer squads with active markers (has orders to follow)
	if self.m_SquadMarkers[s_SquadKey] then
		s_Score = s_Score + 40
	end

	-- Slight penalty for very large squads (spread bots out)
	if s_PlayerCount > 5 then
		s_Score = s_Score - (s_PlayerCount - 5) * 5
	end

	-- Small random factor to prevent always picking same squad
	s_Score = s_Score + MathUtils:GetRandomInt(0, 10)

	return s_Score
end

---Check if a player is a bot
---@param p_Player Player
---@return boolean
function SquadAdapter:IsPlayerBot(p_Player)
	if not p_Player then
		return false
	end

	-- FunBots creates players with certain patterns
	-- Check if name starts with common bot prefixes
	local s_Name = p_Player.name
	if s_Name then
		-- FunBots uses names from a name list, but we can check via BotManager
		-- Try to get bot from FunBots BotManager
		local s_Success, s_BotManager = pcall(function()
			return require('BotManager')
		end)

		if s_Success and s_BotManager and s_BotManager.GetBotByName then
			local s_Bot = s_BotManager:GetBotByName(s_Name)
			return s_Bot ~= nil
		end
	end

	return false
end

---Get squad type from RM
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return string
function SquadAdapter:GetSquadType(p_TeamId, p_SquadId)
	if m_ServerSquadManager and m_ServerSquadManager.GetSquadType then
		return m_ServerSquadManager:GetSquadType(p_TeamId, p_SquadId)
	end
	return "INF" -- Default to infantry
end

-- =============================================
-- Bot Path/Objective Management
-- =============================================

---Get path for a bot based on squad orders
---Called by FunBots' Bot:SetVarsWay hook
---@param p_Bot Bot
---@param p_Player Player|nil
---@param p_UseRandomWay boolean
---@return table|nil Path override data
function SquadAdapter:GetBotPath(p_Bot, p_Player, p_UseRandomWay)
	if not p_Bot or not p_Bot.m_Player then
		return nil
	end

	local s_TeamId = p_Bot.m_Player.teamId
	local s_SquadId = p_Bot.m_Player.squadId

	if s_SquadId == 0 or s_SquadId == nil then
		return nil -- Not in a squad, use default behavior
	end

	-- Check if squad has an objective
	local s_SquadKey = self:GetSquadKey(s_TeamId, s_SquadId)
	local s_Objective = self.m_SquadObjectives[s_SquadKey]

	if s_Objective then
		m_Logger:Write("Bot " .. p_Bot.m_Player.name .. " following squad objective: " .. s_Objective.type)

		-- Return path modification to guide bot toward objective
		-- This will need to integrate with FunBots' pathfinding
		return {
			-- For now, we signal that we want to use squad objective
			-- The actual path integration happens elsewhere
			squadObjective = s_Objective
		}
	end

	return nil -- Use default FunBots pathfinding
end

---Update squad objective from an SL marker
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@param p_Position Vec3
---@param p_MarkerType integer
function SquadAdapter:UpdateSquadObjectiveFromMarker(p_TeamId, p_SquadId, p_Position, p_MarkerType)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)

	local s_ObjectiveType = "move" -- Default

	if p_MarkerType == MarkerType.SquadLeaderAttack then
		s_ObjectiveType = "attack"
	elseif p_MarkerType == MarkerType.SquadLeaderDefend then
		s_ObjectiveType = "defend"
	elseif p_MarkerType == MarkerType.SquadLeaderObserve then
		s_ObjectiveType = "observe"
	elseif p_MarkerType == MarkerType.SquadLeaderBuild then
		s_ObjectiveType = "build"
	elseif p_MarkerType == MarkerType.SquadLeaderDemolish then
		s_ObjectiveType = "demolish"
	elseif p_MarkerType == MarkerType.SquadLeaderMove then
		s_ObjectiveType = "move"
	end

	self.m_SquadObjectives[s_SquadKey] = {
		type = s_ObjectiveType,
		position = p_Position,
		markerType = p_MarkerType,
		timestamp = SharedUtils:GetTimeMS()
	}

	m_Logger:Write("Updated squad objective for " .. s_SquadKey .. ": " .. s_ObjectiveType ..
		" at " .. tostring(p_Position))

	-- Notify SquadCoordinator (if it exists) to update bot behaviors
	Events:Dispatch("RMFunBots:SquadObjectiveChanged", p_TeamId, p_SquadId, self.m_SquadObjectives[s_SquadKey])
end

-- =============================================
-- Squad Information Helpers
-- =============================================

---Get squad key for indexing
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return string
function SquadAdapter:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Get all bots in a squad
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return table[] Array of bot data
function SquadAdapter:GetBotsInSquad(p_TeamId, p_SquadId)
	local s_Bots = {}
	local s_Players = PlayerManager:GetPlayersBySquad(p_TeamId, p_SquadId)

	if not s_Players then
		return s_Bots
	end

	for _, l_Player in ipairs(s_Players) do
		if self:IsPlayerBot(l_Player) then
			s_Bots[#s_Bots + 1] = {
				player = l_Player,
				name = l_Player.name
			}
		end
	end

	return s_Bots
end

---Get the squad leader
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return Player|nil
function SquadAdapter:GetSquadLeader(p_TeamId, p_SquadId)
	return PlayerManager:GetSquadLeader(p_TeamId, p_SquadId)
end

---Check if squad has an active marker/objective
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return boolean
function SquadAdapter:HasSquadObjective(p_TeamId, p_SquadId)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)
	return self.m_SquadObjectives[s_SquadKey] ~= nil
end

---Get squad objective
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return table|nil
function SquadAdapter:GetSquadObjective(p_TeamId, p_SquadId)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)
	return self.m_SquadObjectives[s_SquadKey]
end

---Register a bot with a squad (for tracking)
---@param p_Bot Bot
---@param p_SquadId SquadId|integer
function SquadAdapter:RegisterBotInSquad(p_Bot, p_SquadId)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_TeamId = p_Bot.m_Player.teamId
	local s_SquadKey = self:GetSquadKey(s_TeamId, p_SquadId)

	self.m_BotSquads[s_SquadKey] = self.m_BotSquads[s_SquadKey] or { botCount = 0, bots = {} }
	self.m_BotSquads[s_SquadKey].botCount = self.m_BotSquads[s_SquadKey].botCount + 1
	self.m_BotSquads[s_SquadKey].bots[p_Bot.m_Player.name] = true
end

---Unregister a bot from a squad (for tracking)
---@param p_Bot Bot
---@param p_SquadId SquadId|integer
function SquadAdapter:UnregisterBotFromSquad(p_Bot, p_SquadId)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_TeamId = p_Bot.m_Player.teamId
	local s_SquadKey = self:GetSquadKey(s_TeamId, p_SquadId)

	if self.m_BotSquads[s_SquadKey] then
		self.m_BotSquads[s_SquadKey].botCount = math.max(0, self.m_BotSquads[s_SquadKey].botCount - 1)
		self.m_BotSquads[s_SquadKey].bots[p_Bot.m_Player.name] = nil
	end
end

-- Singleton
if g_SquadAdapter == nil then
	---@type SquadAdapter
	g_SquadAdapter = SquadAdapter()
end

return g_SquadAdapter
