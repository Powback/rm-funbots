---@class RMFunBotsPlugin
---@overload fun():RMFunBotsPlugin
RMFunBotsPlugin = class('RMFunBotsPlugin')

---@type Logger
local m_Logger = Logger("RMFunBotsPlugin", true)

function RMFunBotsPlugin:__init()
	self:RegisterVars()
end

function RMFunBotsPlugin:RegisterVars()
	self.m_IsRegistered = false
	self.m_PluginManager = nil

	-- Adapter references
	self.m_SpawnAdapter = nil
	self.m_KitAdapter = nil
	self.m_SquadAdapter = nil
end

---Register this plugin with FunBots' PluginManager
function RMFunBotsPlugin:Register()
	if self.m_IsRegistered then
		m_Logger:Warning("RM-FunBots plugin is already registered")
		return
	end

	-- Get the FunBots PluginManager
	local s_Success, s_PluginManager = pcall(function()
		return require('PluginManager')
	end)

	if not s_Success or not s_PluginManager then
		m_Logger:Error("Failed to get FunBots PluginManager - is FunBots loaded?")
		return
	end

	self.m_PluginManager = s_PluginManager

	-- Register ourselves as a plugin
	self.m_PluginManager:Register("rm-funbots", self)

	-- Load and initialize adapters
	self:InitializeAdapters()

	-- Register hooks with FunBots
	self:RegisterHooks()

	self.m_IsRegistered = true
	m_Logger:Write("RM-FunBots plugin registered successfully")
end

---Unregister this plugin from FunBots' PluginManager
function RMFunBotsPlugin:Unregister()
	if not self.m_IsRegistered then
		return
	end

	if self.m_PluginManager then
		self.m_PluginManager:Unregister("rm-funbots")
	end

	-- Cleanup adapters
	self:CleanupAdapters()

	self.m_IsRegistered = false
	m_Logger:Write("RM-FunBots plugin unregistered")
end

---Initialize all adapter modules
function RMFunBotsPlugin:InitializeAdapters()
	m_Logger:Write("Initializing adapters...")

	-- Load adapters
	self.m_SpawnAdapter = require('Adapters/SpawnAdapter')
	self.m_KitAdapter = require('Adapters/KitAdapter')
	self.m_SquadAdapter = require('Adapters/SquadAdapter')

	-- Initialize each adapter
	if self.m_SpawnAdapter and self.m_SpawnAdapter.Initialize then
		self.m_SpawnAdapter:Initialize()
	end

	if self.m_KitAdapter and self.m_KitAdapter.Initialize then
		self.m_KitAdapter:Initialize()
	end

	if self.m_SquadAdapter and self.m_SquadAdapter.Initialize then
		self.m_SquadAdapter:Initialize()
	end
end

---Cleanup all adapter modules
function RMFunBotsPlugin:CleanupAdapters()
	if self.m_SpawnAdapter and self.m_SpawnAdapter.Cleanup then
		self.m_SpawnAdapter:Cleanup()
	end

	if self.m_KitAdapter and self.m_KitAdapter.Cleanup then
		self.m_KitAdapter:Cleanup()
	end

	if self.m_SquadAdapter and self.m_SquadAdapter.Cleanup then
		self.m_SquadAdapter:Cleanup()
	end
end

---Register hooks with FunBots' PluginManager
function RMFunBotsPlugin:RegisterHooks()
	if not self.m_PluginManager then
		return
	end

	m_Logger:Write("Registering hooks with FunBots...")

	-- Spawn point override hook
	self.m_PluginManager:AddHook("BotSpawner:GetSpawnPoint", function(p_TeamId, p_SquadId)
		return self.m_SpawnAdapter:GetSpawnPoint(p_TeamId, p_SquadId)
	end, 100)

	-- Squad selection override hook
	self.m_PluginManager:AddHook("BotSpawner:GetSquadToJoin", function(p_TeamId)
		return self.m_SquadAdapter:GetSquadToJoin(p_TeamId)
	end, 100)

	-- Kit selection override hook
	self.m_PluginManager:AddHook("BotSpawner:GetBotKit", function(p_TeamId, p_SquadId)
		return self.m_KitAdapter:GetBotKit(p_TeamId, p_SquadId)
	end, 100)

	-- Path/objective override hook
	self.m_PluginManager:AddHook("Bot:GetPath", function(p_Bot, p_Player, p_UseRandomWay)
		return self.m_SquadAdapter:GetBotPath(p_Bot, p_Player, p_UseRandomWay)
	end, 100)

	-- Spawn path override hook
	self.m_PluginManager:AddHook("GameDirector:GetSpawnPath", function(p_TeamId, p_SquadId, p_OnlyBase)
		return self.m_SpawnAdapter:GetSpawnPath(p_TeamId, p_SquadId, p_OnlyBase)
	end, 100)

	m_Logger:Write("Hooks registered")
end

-- =============================================
-- Plugin Lifecycle Methods (called by PluginManager)
-- =============================================

---Called when plugin is registered
function RMFunBotsPlugin:OnRegister()
	m_Logger:Write("OnRegister called")
end

---Called when plugin is unregistered
function RMFunBotsPlugin:OnUnregister()
	m_Logger:Write("OnUnregister called")
end

---Called when level is loaded
---@param p_LevelName string
---@param p_GameMode string
function RMFunBotsPlugin:OnLevelLoaded(p_LevelName, p_GameMode)
	m_Logger:Write("OnLevelLoaded: " .. p_LevelName .. " (" .. p_GameMode .. ")")

	-- Notify adapters
	if self.m_SpawnAdapter and self.m_SpawnAdapter.OnLevelLoaded then
		self.m_SpawnAdapter:OnLevelLoaded(p_LevelName, p_GameMode)
	end

	if self.m_KitAdapter and self.m_KitAdapter.OnLevelLoaded then
		self.m_KitAdapter:OnLevelLoaded(p_LevelName, p_GameMode)
	end

	if self.m_SquadAdapter and self.m_SquadAdapter.OnLevelLoaded then
		self.m_SquadAdapter:OnLevelLoaded(p_LevelName, p_GameMode)
	end
end

---Called when level is destroyed
function RMFunBotsPlugin:OnLevelDestroy()
	m_Logger:Write("OnLevelDestroy called")

	-- Notify adapters
	if self.m_SpawnAdapter and self.m_SpawnAdapter.OnLevelDestroy then
		self.m_SpawnAdapter:OnLevelDestroy()
	end

	if self.m_KitAdapter and self.m_KitAdapter.OnLevelDestroy then
		self.m_KitAdapter:OnLevelDestroy()
	end

	if self.m_SquadAdapter and self.m_SquadAdapter.OnLevelDestroy then
		self.m_SquadAdapter:OnLevelDestroy()
	end
end

-- Singleton
if g_RMFunBotsPlugin == nil then
	---@type RMFunBotsPlugin
	g_RMFunBotsPlugin = RMFunBotsPlugin()
end

return g_RMFunBotsPlugin
