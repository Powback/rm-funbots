---@class RMFunBotsServer
---@overload fun():RMFunBotsServer
RMFunBotsServer = class('RMFunBotsServer')

---@type Logger
local m_Logger = Logger("RMFunBots", true)

-- Core modules
local m_RMFunBotsPlugin = require('Core/RMFunBotsPlugin')

-- Adapters
local m_SpawnAdapter = require('Adapters/SpawnAdapter')
local m_KitAdapter = require('Adapters/KitAdapter')
local m_SquadAdapter = require('Adapters/SquadAdapter')

-- AI modules
local m_SquadCoordinator = require('AI/SquadCoordinator')
local m_CommandHandler = require('AI/CommandHandler')

-- Tactical AI modules (Phase 2)
local m_TacticsManager = require('AI/Tactics/TacticsManager')
local m_SuppressionManager = require('AI/Tactics/SuppressionManager')
local m_BoundingOverwatch = require('AI/Tactics/BoundingOverwatch')
local m_CoverSystem = require('AI/Tactics/CoverSystem')
local m_VehicleCoordinator = require('AI/Tactics/VehicleCoordinator')
local m_RoomClearing = require('AI/Tactics/RoomClearing')
local m_AmbushSystem = require('AI/Tactics/AmbushSystem')
local m_PatrolSystem = require('AI/Tactics/PatrolSystem')

-- Communications modules
local m_RadioComms = require('AI/Communications/RadioComms')

-- Player command modules
local m_PlayerCommandHandler = require('Commands/PlayerCommandHandler')

-- Voice integration modules (Phase 3)
local m_VoiceBridge = require('Voice/VoiceBridge')

-- Behavior modules (Phase 4)
local m_BehaviorTree = require('AI/Behavior/BehaviorTree')
local m_PersonalitySystem = require('AI/Behavior/PersonalitySystem')

-- Main manager
local m_RMFunBotsManager = require('RMFunBotsManager')

function RMFunBotsServer:__init()
	m_Logger:Write("RM-FunBots Server initializing...")
	self:RegisterVars()
	self:RegisterEvents()
end

function RMFunBotsServer:RegisterVars()
	self.m_IsRMActive = false
	self.m_IsFunBotsActive = false
end

function RMFunBotsServer:RegisterEvents()
	Events:Subscribe('Extension:Loaded', self, self.OnExtensionLoaded)
	Events:Subscribe('Extension:Unloading', self, self.OnExtensionUnloading)
	Events:Subscribe('Level:Loaded', self, self.OnLevelLoaded)
end

---@param p_Extension string
function RMFunBotsServer:OnExtensionLoaded(p_Extension)
	if p_Extension == "RealityMod" then
		m_Logger:Write("RealityMod detected - enabling RM integration")
		self.m_IsRMActive = true
		self:TryInitialize()
	elseif p_Extension == "fun-bots" then
		m_Logger:Write("FunBots detected - enabling FunBots integration")
		self.m_IsFunBotsActive = true
		self:TryInitialize()
	end
end

---@param p_Extension string
function RMFunBotsServer:OnExtensionUnloading(p_Extension)
	if p_Extension == "RealityMod" then
		m_Logger:Write("RealityMod unloading - disabling RM integration")
		self.m_IsRMActive = false
		m_RMFunBotsPlugin:Unregister()
	elseif p_Extension == "fun-bots" then
		m_Logger:Write("FunBots unloading - disabling FunBots integration")
		self.m_IsFunBotsActive = false
		m_RMFunBotsPlugin:Unregister()
	end
end

function RMFunBotsServer:TryInitialize()
	if self.m_IsRMActive and self.m_IsFunBotsActive then
		m_Logger:Write("Both RealityMod and FunBots active - initializing RM-FunBots integration")
		m_RMFunBotsPlugin:Register()
	end
end

function RMFunBotsServer:OnLevelLoaded(p_LevelName, p_GameMode)
	if not self.m_IsRMActive or not self.m_IsFunBotsActive then
		return
	end

	m_Logger:Write("Level loaded: " .. p_LevelName .. " (" .. p_GameMode .. ")")
end

-- Singleton
if g_RMFunBotsServer == nil then
	---@type RMFunBotsServer
	g_RMFunBotsServer = RMFunBotsServer()
end

return g_RMFunBotsServer
