---@class KitAdapter
---@overload fun():KitAdapter
KitAdapter = class('KitAdapter')

---@type Logger
local m_Logger = Logger("KitAdapter", true)

-- RM Manager references (lazy loaded)
local m_KitLimitationManager = nil
local m_KitHelper = nil

-- FunBots kit mapping to RM kits
-- FunBots uses BotKits enum: Assault=1, Engineer=2, Support=3, Recon=4
local FUNBOTS_TO_RM_KIT_MAPPING = {
	-- BotKits.Assault -> Rifleman (default infantry)
	[1] = { "Rifleman", "Medic", "Breacher" },
	-- BotKits.Engineer -> Combat roles with explosives
	[2] = { "CombatEngineer", "LightAntiTank", "HeavyAntiTank" },
	-- BotKits.Support -> Support/suppression roles
	[3] = { "AutomaticRifleman", "MachineGunner", "Grenadier" },
	-- BotKits.Recon -> Reconnaissance/sniper roles
	[4] = { "Marksman", "Sniper", "Spotter" }
}

-- RM Kit priorities for squad composition
-- Higher number = higher priority to fill that role first
local RM_KIT_PRIORITIES = {
	SquadLeader = 100,      -- Must have for squad leader
	SquadLeaderAlt = 99,    -- Alternate SL kit
	Medic = 90,             -- Critical for squad survival
	AutomaticRifleman = 80, -- Fire support
	LightAntiTank = 75,     -- Anti-vehicle capability
	Rifleman = 50,          -- Base infantry (always available)
	CombatEngineer = 45,    -- Construction/destruction
	Grenadier = 40,         -- Area denial
	Breacher = 35,          -- CQB specialist
	MachineGunner = 30,     -- Heavy suppression (limited slots)
	HeavyAntiTank = 25,     -- Heavy anti-vehicle (limited)
	AntiAir = 20,           -- Anti-air (situational)
	Marksman = 15,          -- Precision fire
	Spotter = 10,           -- Recon support
	Sniper = 5,             -- Long range (very limited)
	Crewman = 1,            -- Vehicle crews
	Pilot = 1               -- Aircraft crews
}

function KitAdapter:__init()
	self:RegisterVars()
end

function KitAdapter:RegisterVars()
	self.m_Initialized = false
	self.m_SquadKitAssignments = {} -- Track what kits bots have been assigned
	self.m_TeamKitCounts = {        -- Track kit counts per team
		[1] = {},
		[2] = {}
	}
end

function KitAdapter:Initialize()
	m_Logger:Write("KitAdapter initializing...")

	self:LoadRMManagers()

	if not self.m_Initialized then
		m_Logger:Warning("KitAdapter could not fully initialize - some RM managers not available")
	end

	m_Logger:Write("KitAdapter initialized")
end

function KitAdapter:LoadRMManagers()
	-- Try to load RM's ServerKitLimitationManager
	local s_Success, s_Result = pcall(function()
		return require('__shared/Utils/Library'):Get('ServerKitLimitationManager')
	end)

	if s_Success and s_Result then
		m_KitLimitationManager = s_Result
	else
		if g_ServerKitLimitationManager then
			m_KitLimitationManager = g_ServerKitLimitationManager
		end
	end

	-- Try to load RM's KitHelper
	s_Success, s_Result = pcall(function()
		return require('__shared/Util/KitHelper')
	end)

	if s_Success and s_Result then
		m_KitHelper = s_Result
	else
		if g_KitHelper then
			m_KitHelper = g_KitHelper
		end
	end

	self.m_Initialized = (m_KitHelper ~= nil)

	m_Logger:Write("Loaded RM managers - KitLimitationManager: " .. tostring(m_KitLimitationManager ~= nil) ..
		", KitHelper: " .. tostring(m_KitHelper ~= nil))
end

function KitAdapter:Cleanup()
	m_Logger:Write("KitAdapter cleaning up...")
	self.m_SquadKitAssignments = {}
	self.m_TeamKitCounts = { [1] = {}, [2] = {} }
end

function KitAdapter:OnLevelLoaded(p_LevelName, p_GameMode)
	m_Logger:Write("Level loaded - refreshing kit data")
	self:LoadRMManagers()
	self.m_SquadKitAssignments = {}
	self.m_TeamKitCounts = { [1] = {}, [2] = {} }
end

function KitAdapter:OnLevelDestroy()
	self.m_SquadKitAssignments = {}
	self.m_TeamKitCounts = { [1] = {}, [2] = {} }
end

-- =============================================
-- Kit Selection for Bots
-- =============================================

---Get kit for a bot based on RM rules
---Called by FunBots' BotSpawner:_GetSpawnBotKit hook
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return integer|nil BotKits enum value or nil for default
function KitAdapter:GetBotKit(p_TeamId, p_SquadId)
	if not self.m_Initialized then
		return nil -- Let FunBots handle it
	end

	-- Get the RM kit we want the bot to use
	local s_RMKitName = self:SelectRMKitForBot(p_TeamId, p_SquadId)

	if not s_RMKitName then
		m_Logger:Write("No RM kit selected for bot, using default")
		return nil
	end

	m_Logger:Write("Selected RM kit for bot: " .. s_RMKitName)

	-- Map RM kit back to FunBots kit enum
	local s_FunBotsKit = self:MapRMKitToFunBots(s_RMKitName)

	-- Track the assignment
	self:TrackKitAssignment(p_TeamId, p_SquadId, s_RMKitName)

	return s_FunBotsKit
end

---Select the best RM kit for a bot based on squad composition
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return string|nil RM kit name
function KitAdapter:SelectRMKitForBot(p_TeamId, p_SquadId)
	-- Get available kits for this team
	local s_AvailableKits = self:GetAvailableKitsForTeam(p_TeamId)

	if not s_AvailableKits or #s_AvailableKits == 0 then
		return "Rifleman" -- Fallback to always-available kit
	end

	-- Get current squad composition
	local s_SquadComposition = self:GetSquadComposition(p_TeamId, p_SquadId)

	-- Check if this bot should be squad leader
	local s_IsSquadLeader = self:ShouldBotBeSquadLeader(p_TeamId, p_SquadId, s_SquadComposition)

	if s_IsSquadLeader then
		-- Squad leader must have SL kit
		if self:IsKitAvailable("SquadLeader", p_TeamId, p_SquadId) then
			return "SquadLeader"
		elseif self:IsKitAvailable("SquadLeaderAlt", p_TeamId, p_SquadId) then
			return "SquadLeaderAlt"
		end
	end

	-- Determine what roles the squad needs
	local s_NeededKits = self:DetermineNeededKits(s_SquadComposition, p_TeamId, p_SquadId)

	-- Select the highest priority needed kit that's available
	local s_BestKit = nil
	local s_BestPriority = -1

	for _, l_KitName in ipairs(s_NeededKits) do
		if self:IsKitAvailable(l_KitName, p_TeamId, p_SquadId) then
			local s_Priority = RM_KIT_PRIORITIES[l_KitName] or 0
			if s_Priority > s_BestPriority then
				s_BestPriority = s_Priority
				s_BestKit = l_KitName
			end
		end
	end

	return s_BestKit or "Rifleman"
end

---Determine what kits the squad needs based on current composition
---@param p_SquadComposition table Current squad kit counts
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return string[] Array of needed kit names in priority order
function KitAdapter:DetermineNeededKits(p_SquadComposition, p_TeamId, p_SquadId)
	local s_NeededKits = {}

	-- Every squad needs at least 1-2 medics
	local s_MedicCount = p_SquadComposition["Medic"] or 0
	if s_MedicCount < 2 then
		s_NeededKits[#s_NeededKits + 1] = "Medic"
	end

	-- Squad needs fire support (AR)
	local s_ARCount = p_SquadComposition["AutomaticRifleman"] or 0
	if s_ARCount < 1 then
		s_NeededKits[#s_NeededKits + 1] = "AutomaticRifleman"
	end

	-- Squad needs anti-vehicle capability
	local s_LATCount = p_SquadComposition["LightAntiTank"] or 0
	if s_LATCount < 1 then
		s_NeededKits[#s_NeededKits + 1] = "LightAntiTank"
	end

	-- Add rifleman as fallback (always available)
	s_NeededKits[#s_NeededKits + 1] = "Rifleman"

	-- Add other kits based on squad size
	local s_SquadSize = self:GetSquadSize(p_SquadComposition)

	if s_SquadSize >= 4 then
		-- Larger squads can have more specialized roles
		local s_GrenadierCount = p_SquadComposition["Grenadier"] or 0
		if s_GrenadierCount < 1 then
			s_NeededKits[#s_NeededKits + 1] = "Grenadier"
		end
	end

	if s_SquadSize >= 5 then
		local s_MGCount = p_SquadComposition["MachineGunner"] or 0
		if s_MGCount < 1 then
			s_NeededKits[#s_NeededKits + 1] = "MachineGunner"
		end
	end

	if s_SquadSize >= 6 then
		local s_EngineerCount = p_SquadComposition["CombatEngineer"] or 0
		if s_EngineerCount < 1 then
			s_NeededKits[#s_NeededKits + 1] = "CombatEngineer"
		end
	end

	return s_NeededKits
end

---Check if a kit is available for assignment
---@param p_KitName string
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return boolean
function KitAdapter:IsKitAvailable(p_KitName, p_TeamId, p_SquadId)
	-- Rifleman is always available
	if p_KitName == "Rifleman" then
		return true
	end

	-- Get kit definition
	local s_KitDef = self:GetKitDefinition(p_KitName, p_TeamId)
	if not s_KitDef then
		return false
	end

	-- Check squad size requirement
	if s_KitDef.minSquadMembersCount then
		local s_SquadSize = self:GetSquadMemberCount(p_TeamId, p_SquadId)
		if s_SquadSize < s_KitDef.minSquadMembersCount then
			return false
		end
	end

	-- Check squad limitation
	if s_KitDef.squadLimitation then
		local s_SquadKitCount = self:GetSquadKitCount(p_TeamId, p_SquadId, p_KitName)
		if s_SquadKitCount >= s_KitDef.squadLimitation then
			return false
		end
	end

	-- Check team limitation
	if s_KitDef.teamLimitation then
		local s_TeamKitCount = self:GetTeamKitCount(p_TeamId, p_KitName)
		if s_TeamKitCount >= s_KitDef.teamLimitation then
			return false
		end
	end

	return true
end

---Get kit definition from RM
---@param p_KitName string
---@param p_TeamId TeamId|integer
---@return table|nil KitDefinition
function KitAdapter:GetKitDefinition(p_KitName, p_TeamId)
	if not m_KitHelper then
		return nil
	end

	local s_Kits = m_KitHelper:GetKitsByTeam(p_TeamId)
	if s_Kits then
		return s_Kits[p_KitName]
	end

	return nil
end

---Get available kits for a team
---@param p_TeamId TeamId|integer
---@return string[] Array of kit names
function KitAdapter:GetAvailableKitsForTeam(p_TeamId)
	if not m_KitHelper then
		return { "Rifleman" }
	end

	local s_Kits = m_KitHelper:GetKitsByTeam(p_TeamId)
	if not s_Kits then
		return { "Rifleman" }
	end

	local s_KitNames = {}
	for l_Name, _ in pairs(s_Kits) do
		s_KitNames[#s_KitNames + 1] = l_Name
	end

	return s_KitNames
end

---Map RM kit name to FunBots kit enum
---@param p_RMKitName string
---@return integer BotKits enum value
function KitAdapter:MapRMKitToFunBots(p_RMKitName)
	-- Map RM kits to closest FunBots equivalent
	local s_Mapping = {
		-- Assault-like kits (medic, rifleman, CQB)
		Rifleman = 1,          -- BotKits.Assault
		Medic = 1,
		Breacher = 1,
		SquadLeader = 1,
		SquadLeaderAlt = 1,

		-- Engineer-like kits (explosives, anti-vehicle)
		CombatEngineer = 2,    -- BotKits.Engineer
		LightAntiTank = 2,
		HeavyAntiTank = 2,
		AntiAir = 2,

		-- Support-like kits (suppression, area denial)
		AutomaticRifleman = 3, -- BotKits.Support
		MachineGunner = 3,
		Grenadier = 3,

		-- Recon-like kits (precision, spotting)
		Marksman = 4,          -- BotKits.Recon
		Sniper = 4,
		Spotter = 4,

		-- Vehicle crews (default to assault)
		Crewman = 1,
		Pilot = 1
	}

	return s_Mapping[p_RMKitName] or 1 -- Default to Assault
end

---Track kit assignment for a bot
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@param p_KitName string
function KitAdapter:TrackKitAssignment(p_TeamId, p_SquadId, p_KitName)
	-- Initialize tracking tables if needed
	local s_TeamKey = tostring(p_TeamId)
	local s_SquadKey = s_TeamKey .. "_" .. tostring(p_SquadId)

	self.m_SquadKitAssignments[s_SquadKey] = self.m_SquadKitAssignments[s_SquadKey] or {}
	self.m_SquadKitAssignments[s_SquadKey][p_KitName] = (self.m_SquadKitAssignments[s_SquadKey][p_KitName] or 0) + 1

	self.m_TeamKitCounts[p_TeamId] = self.m_TeamKitCounts[p_TeamId] or {}
	self.m_TeamKitCounts[p_TeamId][p_KitName] = (self.m_TeamKitCounts[p_TeamId][p_KitName] or 0) + 1
end

---Get current squad composition (kit counts)
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return table<string, integer> Kit name to count mapping
function KitAdapter:GetSquadComposition(p_TeamId, p_SquadId)
	local s_SquadKey = tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
	return self.m_SquadKitAssignments[s_SquadKey] or {}
end

---Get squad kit count for a specific kit
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@param p_KitName string
---@return integer
function KitAdapter:GetSquadKitCount(p_TeamId, p_SquadId, p_KitName)
	local s_Composition = self:GetSquadComposition(p_TeamId, p_SquadId)
	return s_Composition[p_KitName] or 0
end

---Get team kit count for a specific kit
---@param p_TeamId TeamId|integer
---@param p_KitName string
---@return integer
function KitAdapter:GetTeamKitCount(p_TeamId, p_KitName)
	local s_TeamKits = self.m_TeamKitCounts[p_TeamId] or {}
	return s_TeamKits[p_KitName] or 0
end

---Get total squad size from composition
---@param p_Composition table<string, integer>
---@return integer
function KitAdapter:GetSquadSize(p_Composition)
	local s_Size = 0
	for _, l_Count in pairs(p_Composition) do
		s_Size = s_Size + l_Count
	end
	return s_Size
end

---Get actual squad member count
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@return integer
function KitAdapter:GetSquadMemberCount(p_TeamId, p_SquadId)
	local s_Players = PlayerManager:GetPlayersBySquad(p_TeamId, p_SquadId)
	return s_Players and #s_Players or 0
end

---Check if bot should be assigned as squad leader
---@param p_TeamId TeamId|integer
---@param p_SquadId SquadId|integer
---@param p_SquadComposition table
---@return boolean
function KitAdapter:ShouldBotBeSquadLeader(p_TeamId, p_SquadId, p_SquadComposition)
	-- Check if squad already has a leader with SL kit
	local s_HasSLKit = (p_SquadComposition["SquadLeader"] or 0) > 0 or
	                   (p_SquadComposition["SquadLeaderAlt"] or 0) > 0

	if s_HasSLKit then
		return false
	end

	-- Check if this is the first bot in the squad
	local s_SquadSize = self:GetSquadSize(p_SquadComposition)
	return s_SquadSize == 0
end

-- Singleton
if g_KitAdapter == nil then
	---@type KitAdapter
	g_KitAdapter = KitAdapter()
end

return g_KitAdapter
