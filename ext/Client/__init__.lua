---@class RMFunBotsClient
---@overload fun():RMFunBotsClient
RMFunBotsClient = class('RMFunBotsClient')

---@type Logger
local m_Logger = Logger("RMFunBotsClient", true)

-- Voice module
local m_VoiceCapture = require('Voice/VoiceCapture')

-- UI modules
local m_CommandMenu = require('UI/CommandMenu')

function RMFunBotsClient:__init()
	m_Logger:Write("RM-FunBots Client initializing...")
	self:RegisterVars()
	self:RegisterEvents()
end

function RMFunBotsClient:RegisterVars()
	self.m_IsUILoaded = false
end

function RMFunBotsClient:RegisterEvents()
	Events:Subscribe('Extension:Loaded', self, self.OnExtensionLoaded)
	Events:Subscribe('Level:Loaded', self, self.OnLevelLoaded)
	Events:Subscribe('Level:Destroy', self, self.OnLevelDestroy)

	-- UI events
	Events:Subscribe('UI:PushScreen', self, self.OnUILoaded)
end

function RMFunBotsClient:OnExtensionLoaded(p_Name)
	if p_Name == self._ExtensionName then
		m_Logger:Write("Client extension loaded")
	end
end

function RMFunBotsClient:OnLevelLoaded(p_LevelName, p_GameMode)
	m_Logger:Write("Level loaded: " .. p_LevelName)

	-- Initialize WebUI for voice
	if not self.m_IsUILoaded then
		WebUI:Init()
		WebUI:Show()
		self.m_IsUILoaded = true
	end
end

function RMFunBotsClient:OnLevelDestroy()
	self.m_IsUILoaded = false
end

function RMFunBotsClient:OnUILoaded(p_ScreenName)
	-- Additional UI setup if needed
end

-- Singleton
if g_RMFunBotsClient == nil then
	---@type RMFunBotsClient
	g_RMFunBotsClient = RMFunBotsClient()
end

return g_RMFunBotsClient
