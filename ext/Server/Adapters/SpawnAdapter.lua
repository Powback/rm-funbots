---@class SpawnAdapter
---@overload fun():SpawnAdapter
SpawnAdapter = class('SpawnAdapter')

---@type Logger
local m_Logger = Logger("SpawnAdapter", true)

-- RM Manager references (lazy loaded)
local m_SpawnPointManager = nil
local m_FobManager = nil
local m_RallyPointManager = nil

function SpawnAdapter:__init()
	self:RegisterVars()
end

function SpawnAdapter:RegisterVars()
	self.m_Initialized = false
	self.m_CachedSpawnPoints = {}
	self.m_LastCacheUpdate = 0
	self.m_CacheTimeout = 1.0 -- Refresh cache every 1 second
end

function SpawnAdapter:Initialize()
	m_Logger:Write("SpawnAdapter initializing...")

	-- Try to get RM managers
	self:LoadRMManagers()

	if not self.m_Initialized then
		m_Logger:Warning("SpawnAdapter could not initialize - RM managers not available")
		return
	end

	m_Logger:Write("SpawnAdapter initialized successfully")
end

function SpawnAdapter:LoadRMManagers()
	-- Try to load RM's ServerSpawnPointManager
	local s_Success, s_Result = pcall(function()
		return require('__shared/Utils/Library'):Get('ServerSpawnPointManager')
	end)

	if s_Success and s_Result then
		m_SpawnPointManager = s_Result
	else
		-- Alternative: Try global
		if g_ServerSpawnPointManager then
			m_SpawnPointManager = g_ServerSpawnPointManager
		end
	end

	-- Try to load RM's FobManager
	s_Success, s_Result = pcall(function()
		return require('__shared/Utils/Library'):Get('FobManager')
	end)

	if s_Success and s_Result then
		m_FobManager = s_Result
	else
		if g_FobManager then
			m_FobManager = g_FobManager
		end
	end

	-- Try to load RM's RallyPointManager
	s_Success, s_Result = pcall(function()
		return require('__shared/Utils/Library'):Get('RallyPointManager')
	end)

	if s_Success and s_Result then
		m_RallyPointManager = s_Result
	else
		if g_RallyPointManager then
			m_RallyPointManager = g_RallyPointManager
		end
	end

	self.m_Initialized = (m_SpawnPointManager ~= nil)

	if self.m_Initialized then
		m_Logger:Write("Loaded RM managers - SpawnPointManager: " .. tostring(m_SpawnPointManager ~= nil) ..
			", FobManager: " .. tostring(m_FobManager ~= nil) ..
			", RallyPointManager: " .. tostring(m_RallyPointManager ~= nil))
	end
end

function SpawnAdapter:Cleanup()
	m_Logger:Write("SpawnAdapter cleaning up...")
	self.m_CachedSpawnPoints = {}
	self.m_Initialized = false
end

function SpawnAdapter:OnLevelLoaded(p_LevelName, p_GameMode)
	m_Logger:Write("Level loaded - refreshing RM manager references")
	self:LoadRMManagers()
	self.m_CachedSpawnPoints = {}
end

function SpawnAdapter:OnLevelDestroy()
	self.m_CachedSpawnPoints = {}
end

-- =============================================
-- Spawn Point Selection for Bots
-- =============================================

---Get spawn point for a bot
---Called by FunBots' BotSpawner:_GetSpawnPoint hook
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return table|nil spawnData Table with {targetNode, invertDirection, vehicleToSpawnIn} or nil for default
function SpawnAdapter:GetSpawnPoint(p_TeamId, p_SquadId)
	if not self.m_Initialized or not m_SpawnPointManager then
		return nil -- Let FunBots handle it
	end

	-- Get available spawn points for this team
	local s_SpawnPoints = self:GetAvailableSpawnPoints(p_TeamId, p_SquadId)

	if #s_SpawnPoints == 0 then
		m_Logger:Write("No available RM spawn points for team " .. tostring(p_TeamId) .. ", squad " .. tostring(p_SquadId))
		return nil -- Let FunBots use default behavior
	end

	-- Select a spawn point using weighted selection
	local s_SelectedSpawn = self:SelectBestSpawnPoint(s_SpawnPoints, p_TeamId, p_SquadId)

	if not s_SelectedSpawn then
		return nil
	end

	m_Logger:Write("Selected RM spawn point: " .. s_SelectedSpawn.name .. " (" .. s_SelectedSpawn.type .. ")")

	-- Return spawn data in format FunBots expects
	-- We return a custom spawn position that FunBots will use
	return {
		targetNode = {
			Position = s_SelectedSpawn.position,
			Data = {
				Objectives = {},
				SpawnType = s_SelectedSpawn.type
			}
		},
		invertDirection = false,
		vehicleToSpawnIn = nil
	}
end

---Get spawn path for GameDirector hook
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@param p_OnlyBase boolean
---@return table|nil
function SpawnAdapter:GetSpawnPath(p_TeamId, p_SquadId, p_OnlyBase)
	if not self.m_Initialized or not m_SpawnPointManager then
		return nil -- Let FunBots handle it
	end

	-- For now, we let FunBots handle path selection
	-- The spawn point selection is where we inject RM spawns
	return nil
end

---Get available spawn points for a team/squad from RM
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return table[] Array of spawn point data
function SpawnAdapter:GetAvailableSpawnPoints(p_TeamId, p_SquadId)
	local s_Result = {}

	-- Get all spawn points from RM
	local s_AllSpawnPoints = m_SpawnPointManager:GetSpawnPoints(p_TeamId)

	if not s_AllSpawnPoints then
		return s_Result
	end

	for l_Id, l_SpawnPoint in pairs(s_AllSpawnPoints) do
		-- Check if spawn point is available
		if not l_SpawnPoint.isOverrun then
			-- Check squad restrictions
			-- SquadNone = team-wide (base/FOB), specific squad = only that squad (Rally)
			if l_SpawnPoint.squadId == SquadId.SquadNone or l_SpawnPoint.squadId == p_SquadId then
				s_Result[#s_Result + 1] = {
					id = l_Id,
					position = l_SpawnPoint.position,
					name = l_SpawnPoint.name,
					type = l_SpawnPoint.type,
					squadId = l_SpawnPoint.squadId
				}
			end
		end
	end

	return s_Result
end

---Select the best spawn point for a bot using weighted selection
---@param p_SpawnPoints table[] Available spawn points
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return table|nil Selected spawn point
function SpawnAdapter:SelectBestSpawnPoint(p_SpawnPoints, p_TeamId, p_SquadId)
	if #p_SpawnPoints == 0 then
		return nil
	end

	-- Weight spawn points based on type and squad preferences
	-- Priority: Rally Point (if squad has one) > FOB > Base Spawn
	local s_WeightedPoints = {}
	local s_TotalWeight = 0

	for _, l_SpawnPoint in ipairs(p_SpawnPoints) do
		local s_Weight = 1

		-- SpawnPointType values from RM Enums
		-- SpawnPointType.Spawn = base spawn
		-- SpawnPointType.Fob = FOB spawn
		-- SpawnPointType.RallyPoint = Rally Point spawn

		if l_SpawnPoint.type == "RallyPoint" or l_SpawnPoint.type == 3 then
			-- Rally Points are highest priority for bots in that squad
			if l_SpawnPoint.squadId == p_SquadId then
				s_Weight = 100 -- Strong preference for squad's rally point
			end
		elseif l_SpawnPoint.type == "Fob" or l_SpawnPoint.type == 2 then
			-- FOBs are good for team-wide spawning
			s_Weight = 50
		else
			-- Base spawns are fallback
			s_Weight = 10
		end

		s_WeightedPoints[#s_WeightedPoints + 1] = {
			spawnPoint = l_SpawnPoint,
			weight = s_Weight
		}
		s_TotalWeight = s_TotalWeight + s_Weight
	end

	-- Weighted random selection
	local s_RandomValue = MathUtils:GetRandomInt(1, s_TotalWeight)
	local s_CurrentWeight = 0

	for _, l_WeightedPoint in ipairs(s_WeightedPoints) do
		s_CurrentWeight = s_CurrentWeight + l_WeightedPoint.weight
		if s_RandomValue <= s_CurrentWeight then
			return l_WeightedPoint.spawnPoint
		end
	end

	-- Fallback to first point
	return p_SpawnPoints[1]
end

---Check if a Rally Point exists for a squad
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return boolean
function SpawnAdapter:HasRallyPoint(p_TeamId, p_SquadId)
	if not m_RallyPointManager then
		return false
	end

	local s_RallyPoint = m_RallyPointManager:GetRallyPointOfSquad(p_TeamId, p_SquadId)
	return s_RallyPoint ~= nil
end

---Get Rally Point position for a squad
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return Vec3|nil
function SpawnAdapter:GetRallyPointPosition(p_TeamId, p_SquadId)
	if not m_RallyPointManager then
		return nil
	end

	local s_RallyPoint = m_RallyPointManager:GetRallyPointOfSquad(p_TeamId, p_SquadId)
	if s_RallyPoint then
		return s_RallyPoint.position
	end

	return nil
end

---Get closest FOB to a position
---@param p_Position Vec3
---@param p_TeamId TeamId|integer
---@return table|nil FobInfo
function SpawnAdapter:GetClosestFob(p_Position, p_TeamId)
	if not m_FobManager then
		return nil
	end

	-- FobManager expects Vec2 for position
	local s_Pos2D = Vec2(p_Position.x, p_Position.z)
	return m_FobManager:ClosestFobWithinDistance(s_Pos2D, 10000, p_TeamId, true)
end

-- Singleton
if g_SpawnAdapter == nil then
	---@type SpawnAdapter
	g_SpawnAdapter = SpawnAdapter()
end

return g_SpawnAdapter
