---@class RMFunBotsManager
---@overload fun():RMFunBotsManager
RMFunBotsManager = class('RMFunBotsManager')

---@type Logger
local m_Logger = Logger("RMFunBotsManager", true)

-- Import all systems
local m_Config = require('Shared/Config')
local m_Utilities = require('Shared/Utilities')

-- Tactical systems
local m_TacticsManager = require('AI/Tactics/TacticsManager')
local m_SuppressionManager = require('AI/Tactics/SuppressionManager')
local m_BoundingOverwatch = require('AI/Tactics/BoundingOverwatch')
local m_CoverSystem = require('AI/Tactics/CoverSystem')
local m_VehicleCoordinator = require('AI/Tactics/VehicleCoordinator')
local m_RoomClearing = require('AI/Tactics/RoomClearing')
local m_AmbushSystem = require('AI/Tactics/AmbushSystem')
local m_PatrolSystem = require('AI/Tactics/PatrolSystem')

-- Communications
local m_RadioComms = require('AI/Communications/RadioComms')

-- Behavior systems
local m_BehaviorTree = require('AI/Behavior/BehaviorTree')
local m_PersonalitySystem = require('AI/Behavior/PersonalitySystem')

-- Voice
local m_VoiceBridge = require('Voice/VoiceBridge')

function RMFunBotsManager:__init()
	self:RegisterVars()
	self:RegisterEvents()
	self:SetupBehaviorTrees()
	m_Logger:Write("RMFunBotsManager initialized - all systems loaded")
end

function RMFunBotsManager:RegisterVars()
	-- Manager state
	self.m_IsInitialized = false
	self.m_IsEnabled = true

	-- Performance tracking
	self.m_LastTickTime = 0
	self.m_TickCount = 0

	-- Bot tracking
	---@type table<string, ManagedBot>
	self.m_ManagedBots = {}
end

---@class ManagedBot
---@field bot Bot
---@field personality Personality
---@field treeInstance TreeInstance
---@field lastUpdateTime number

function RMFunBotsManager:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('Level:Loaded', self, self.OnLevelLoaded)
	Events:Subscribe('Level:Destroy', self, self.OnLevelDestroy)

	-- Bot lifecycle events
	Events:Subscribe('Bot:Spawned', self, self.OnBotSpawned)
	Events:Subscribe('Bot:Destroyed', self, self.OnBotDestroyed)

	-- Tactical events
	Events:Subscribe('RMFunBots:SquadOrderReceived', self, self.OnSquadOrder)
	Events:Subscribe('RMFunBots:VoiceCommand', self, self.OnVoiceCommand)

	-- Console commands
	self:RegisterConsoleCommands()
end

-- =============================================
-- Lifecycle
-- =============================================

function RMFunBotsManager:OnLevelLoaded(p_LevelName, p_GameMode)
	m_Logger:Write("Level loaded: " .. p_LevelName)

	self.m_IsInitialized = true
	self.m_ManagedBots = {}

	-- Initialize all bots on map
	self:InitializeAllBots()
end

function RMFunBotsManager:OnLevelDestroy()
	self.m_IsInitialized = false
	self.m_ManagedBots = {}
end

function RMFunBotsManager:OnBotSpawned(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	self:ManageBot(p_Bot)
end

function RMFunBotsManager:OnBotDestroyed(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_Name = p_Bot.m_Player.name
	self.m_ManagedBots[s_Name] = nil
end

-- =============================================
-- Bot Management
-- =============================================

---Initialize all existing bots
function RMFunBotsManager:InitializeAllBots()
	-- Get all bots from BotManager
	local s_Success, s_BotManager = pcall(function()
		return require('__shared/BotManager')
	end)

	if s_Success and s_BotManager and s_BotManager.m_Bots then
		for _, l_Bot in pairs(s_BotManager.m_Bots) do
			self:ManageBot(l_Bot)
		end
	end
end

---Start managing a bot
---@param p_Bot Bot
function RMFunBotsManager:ManageBot(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_Name = p_Bot.m_Player.name

	-- Assign personality
	local s_Personality = m_PersonalitySystem:AssignPersonality(p_Bot)

	-- Create behavior tree instance
	local s_TreeName = self:SelectBehaviorTree(p_Bot)
	local s_TreeInstance = m_BehaviorTree:CreateInstance(p_Bot, s_TreeName)

	-- Store managed bot
	self.m_ManagedBots[s_Name] = {
		bot = p_Bot,
		personality = s_Personality,
		treeInstance = s_TreeInstance,
		lastUpdateTime = SharedUtils:GetTimeMS(),
	}

	m_Logger:Write("Managing bot: " .. s_Name)
end

---Select behavior tree for bot
---@param p_Bot Bot
---@return string
function RMFunBotsManager:SelectBehaviorTree(p_Bot)
	local s_Kit = p_Bot.m_Kit or "assault"
	local s_Personality = m_PersonalitySystem:GetPersonality(p_Bot)

	if s_Personality then
		-- Use personality-specific tree if available
		local s_TreeName = "combat_" .. s_Personality.archetype
		if m_BehaviorTree.m_Trees[s_TreeName] then
			return s_TreeName
		end
	end

	-- Kit-based fallback
	local s_KitTrees = {
		assault = "combat_assault",
		engineer = "combat_support",
		support = "combat_support",
		recon = "combat_sniper",
		medic = "combat_support",
	}

	return s_KitTrees[s_Kit] or "combat_basic"
end

-- =============================================
-- Main Update
-- =============================================

---Main update loop
---@param p_DeltaTime number
function RMFunBotsManager:OnUpdate(p_DeltaTime)
	if not self.m_IsInitialized or not self.m_IsEnabled then
		return
	end

	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Update managed bots
	for l_Name, l_Managed in pairs(self.m_ManagedBots) do
		if l_Managed.bot and l_Managed.bot.m_Player then
			-- Throttle updates per bot
			local s_TimeSinceUpdate = s_CurrentTime - l_Managed.lastUpdateTime
			if s_TimeSinceUpdate >= 100 then -- 10 Hz per bot
				self:UpdateBot(l_Managed, p_DeltaTime)
				l_Managed.lastUpdateTime = s_CurrentTime
			end
		end
	end

	-- Performance tracking
	self.m_TickCount = self.m_TickCount + 1
	if self.m_TickCount % 1000 == 0 then
		local s_Elapsed = s_CurrentTime - self.m_LastTickTime
		m_Logger:Write("Performance: " .. math.floor(1000000 / s_Elapsed) .. " ticks/sec, " ..
			tostring(#self.m_ManagedBots) .. " bots")
		self.m_LastTickTime = s_CurrentTime
	end
end

---Update a single bot
---@param p_Managed ManagedBot
---@param p_DeltaTime number
function RMFunBotsManager:UpdateBot(p_Managed, p_DeltaTime)
	local s_Bot = p_Managed.bot

	-- Run behavior tree if available
	if p_Managed.treeInstance then
		m_BehaviorTree:Update(s_Bot, p_DeltaTime)
	end

	-- Apply personality modifiers
	self:ApplyPersonalityModifiers(s_Bot)

	-- Check for tactical situations
	self:CheckTacticalSituation(s_Bot)
end

---Apply personality modifiers to bot
---@param p_Bot Bot
function RMFunBotsManager:ApplyPersonalityModifiers(p_Bot)
	local s_Personality = m_PersonalitySystem:GetPersonality(p_Bot)
	if not s_Personality then
		return
	end

	-- Apply accuracy modifier
	local s_IsSuppressed = m_SuppressionManager:IsSuppressed(p_Bot.m_Player.name)
	local s_IsMoving = p_Bot.m_IsMoving or false
	local s_AccuracyMod = m_PersonalitySystem:GetAccuracyModifier(p_Bot, s_IsMoving, s_IsSuppressed)

	-- Would apply to bot's accuracy here
	p_Bot.m_AccuracyModifier = s_AccuracyMod

	-- Apply reaction modifier
	local s_ReactionMod = m_PersonalitySystem:GetReactionModifier(p_Bot)
	p_Bot.m_ReactionModifier = s_ReactionMod
end

---Check and respond to tactical situations
---@param p_Bot Bot
function RMFunBotsManager:CheckTacticalSituation(p_Bot)
	if not p_Bot.m_Player or not p_Bot.m_Player.soldier then
		return
	end

	-- Check if should take cover
	if p_Bot.m_UnderFire then
		local s_ShouldCover = m_PersonalitySystem:ShouldTakeCover(p_Bot, 0.7)
		if s_ShouldCover and not p_Bot.m_InCover then
			local s_ThreatDir = p_Bot.m_LastThreatDirection
			local s_CoverPos = m_CoverSystem:FindCover(p_Bot, s_ThreatDir, 15)
			if s_CoverPos then
				m_CoverSystem:MoveToCover(p_Bot, s_CoverPos)
			end
		end
	end
end

-- =============================================
-- Orders & Commands
-- =============================================

---Handle squad order from player or SL
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Order string
---@param p_Data table|nil
function RMFunBotsManager:OnSquadOrder(p_TeamId, p_SquadId, p_Order, p_Data)
	m_Logger:Write("Squad order: " .. p_Order .. " for squad " .. p_TeamId .. "_" .. p_SquadId)

	-- Dispatch to appropriate system
	if p_Order == "assault" then
		m_TacticsManager:StartAssault(p_TeamId, p_SquadId, p_Data.target)

	elseif p_Order == "defend" then
		m_TacticsManager:SetSquadMode(p_TeamId, p_SquadId, "defense")

	elseif p_Order == "flank_left" or p_Order == "flank_right" then
		local s_Dir = p_Order == "flank_left" and "left" or "right"
		m_TacticsManager:StartFlankingManeuver(p_TeamId, p_SquadId, s_Dir, p_Data.target)

	elseif p_Order == "ambush" then
		m_AmbushSystem:SetupAmbush(p_TeamId, p_SquadId, p_Data.position, p_Data.direction)

	elseif p_Order == "patrol" then
		m_PatrolSystem:StartPatrol(p_TeamId, p_SquadId, "area", nil, p_Data.center, p_Data.radius)

	elseif p_Order == "breach" then
		m_RoomClearing:StartClearing(p_TeamId, p_SquadId, p_Data.entry, p_Data.direction)

	elseif p_Order == "suppress" then
		local s_Bots = m_Utilities:GetBotsInSquad(p_TeamId, p_SquadId)
		for _, l_Bot in ipairs(s_Bots) do
			m_SuppressionManager:StartSuppressiveFire(l_Bot, p_Data.target, 5.0)
		end

	elseif p_Order == "move" then
		m_BoundingOverwatch:StartManeuver(p_TeamId, p_SquadId, p_Data.target, "successive")

	elseif p_Order == "hold" then
		m_TacticsManager:SetSquadMode(p_TeamId, p_SquadId, "defense")

	elseif p_Order == "retreat" or p_Order == "fall_back" then
		m_TacticsManager:SetSquadMode(p_TeamId, p_SquadId, "retreat")

	elseif p_Order == "status" then
		-- Have bots report status
		local s_Bots = m_Utilities:GetBotsInSquad(p_TeamId, p_SquadId)
		for _, l_Bot in ipairs(s_Bots) do
			m_RadioComms:SendMessage(l_Bot, "status_report", {})
		end
	end
end

---Handle voice command from player
---@param p_Player Player
---@param p_Command string
---@param p_Data table
function RMFunBotsManager:OnVoiceCommand(p_Player, p_Command, p_Data)
	local s_TeamId = p_Player.teamId
	local s_SquadId = p_Player.squadId

	if not s_SquadId or s_SquadId <= 0 then
		return
	end

	-- Convert voice command to squad order
	local s_OrderMap = {
		MOVE = "move",
		HOLD = "hold",
		ATTACK = "assault",
		DEFEND = "defend",
		FOLLOW = "follow",
		COVER = "cover",
		SUPPRESS = "suppress",
		FLANK = "flank",
		FALL_BACK = "fall_back",
		HALT = "hold",
		SPREAD_OUT = "spread",
		TIGHTEN_UP = "tighten",
		STATUS = "status",
		OVERWATCH = "overwatch",
		BREACH = "breach",
	}

	local s_Order = s_OrderMap[p_Command] or p_Command:lower()

	-- Handle flank direction
	if p_Command == "FLANK" then
		s_Order = "flank_" .. (p_Data.parameters.direction or "left")
	end

	-- Get target position
	local s_Target = nil
	if p_Player.soldier then
		-- Use look direction for target
		local s_Trans = p_Player.soldier.worldTransform
		local s_Forward = s_Trans.forward
		s_Target = Vec3(
			s_Trans.trans.x + s_Forward.x * 50,
			s_Trans.trans.y,
			s_Trans.trans.z + s_Forward.z * 50
		)
	end

	-- Dispatch order
	self:OnSquadOrder(s_TeamId, s_SquadId, s_Order, {
		target = s_Target,
		parameters = p_Data.parameters,
	})
end

-- =============================================
-- Behavior Trees Setup
-- =============================================

---Setup default behavior trees
function RMFunBotsManager:SetupBehaviorTrees()
	local BT = m_BehaviorTree

	-- Basic combat tree
	local s_CombatBasic = BT:Selector("CombatRoot", {
		-- Priority 1: Under fire - take cover
		BT:Sequence("UnderFireSequence", {
			BT:Condition("IsUnderFire", function(bot, bb) return bb.isUnderFire end),
			BT:Action("TakeCover", function(bot, bb, dt)
				-- Trigger cover seeking
				return BT.Status.Running
			end),
		}),

		-- Priority 2: Has target - engage
		BT:Sequence("EngageSequence", {
			BT:Condition("HasTarget", function(bot, bb) return bb.hasTarget end),
			BT:Action("Engage", function(bot, bb, dt)
				bot._Shoot = true
				return BT.Status.Running
			end),
		}),

		-- Priority 3: Has order - execute
		BT:Sequence("OrderSequence", {
			BT:Condition("HasOrder", function(bot, bb) return bb.hasOrder end),
			BT:Action("ExecuteOrder", function(bot, bb, dt)
				-- Order execution handled by tactical systems
				return BT.Status.Running
			end),
		}),

		-- Default: Idle/patrol
		BT:Action("Idle", function(bot, bb, dt)
			return BT.Status.Success
		end),
	})

	BT:RegisterTree("combat_basic", s_CombatBasic)

	-- Assault tree (aggressive)
	local s_CombatAssault = BT:Selector("AssaultRoot", {
		BT:Sequence("AggressiveEngage", {
			BT:Condition("HasTarget", function(bot, bb) return bb.hasTarget end),
			BT:Parallel("AttackAndMove", {
				BT:Action("Attack", function(bot, bb, dt)
					bot._Shoot = true
					return BT.Status.Running
				end),
				BT:Action("Advance", function(bot, bb, dt)
					-- Move toward target
					return BT.Status.Running
				end),
			}, "all", "one"),
		}),
		s_CombatBasic,
	})

	BT:RegisterTree("combat_assault", s_CombatAssault)
	BT:RegisterTree("combat_aggressive", s_CombatAssault)

	-- Support tree
	local s_CombatSupport = BT:Selector("SupportRoot", {
		-- Help teammates first
		BT:Sequence("SupportTeammate", {
			BT:Condition("TeammateNeedsHelp", function(bot, bb)
				-- Check for nearby downed teammates
				return false
			end),
			BT:Action("AssistTeammate", function(bot, bb, dt)
				return BT.Status.Running
			end),
		}),
		-- Provide suppressive fire
		BT:Sequence("SuppressEnemy", {
			BT:Condition("HasTarget", function(bot, bb) return bb.hasTarget end),
			BT:Action("Suppress", function(bot, bb, dt)
				bot._Shoot = true
				return BT.Status.Running
			end),
		}),
		s_CombatBasic,
	})

	BT:RegisterTree("combat_support", s_CombatSupport)

	-- Sniper tree (cautious)
	local s_CombatSniper = BT:Selector("SniperRoot", {
		-- Stay in cover, precise shots
		BT:Sequence("PreciseEngagement", {
			BT:Condition("HasTarget", function(bot, bb) return bb.hasTarget end),
			BT:Condition("IsInCover", function(bot, bb) return bb.isInCover end),
			BT:Action("AimedShot", function(bot, bb, dt)
				-- Slower, more accurate shooting
				return BT.Status.Running
			end),
		}),
		-- Find cover first
		BT:Sequence("FindCover", {
			BT:Inverter(BT:Condition("IsInCover", function(bot, bb) return bb.isInCover end)),
			BT:Action("SeekCover", function(bot, bb, dt)
				return BT.Status.Running
			end),
		}),
		s_CombatBasic,
	})

	BT:RegisterTree("combat_sniper", s_CombatSniper)

	m_Logger:Write("Behavior trees registered")
end

-- =============================================
-- Console Commands
-- =============================================

function RMFunBotsManager:RegisterConsoleCommands()
	Console:Register('rmfb_enable', 'Enable/disable RM-FunBots AI', function(args)
		self.m_IsEnabled = args[1] ~= "0"
		m_Logger:Write("RM-FunBots AI " .. (self.m_IsEnabled and "enabled" or "disabled"))
	end)

	Console:Register('rmfb_debug', 'Toggle debug mode', function(args)
		m_Config.Debug.Enabled = not m_Config.Debug.Enabled
		m_Logger:Write("Debug mode: " .. tostring(m_Config.Debug.Enabled))
	end)

	Console:Register('rmfb_stats', 'Show bot statistics', function(args)
		local s_Count = 0
		for _ in pairs(self.m_ManagedBots) do
			s_Count = s_Count + 1
		end
		m_Logger:Write("Managed bots: " .. s_Count)
	end)

	Console:Register('rmfb_order', 'Send order to squad', function(args)
		if #args < 3 then
			m_Logger:Write("Usage: rmfb_order <team> <squad> <order>")
			return
		end
		local s_TeamId = tonumber(args[1])
		local s_SquadId = tonumber(args[2])
		local s_Order = args[3]
		self:OnSquadOrder(s_TeamId, s_SquadId, s_Order, {})
	end)
end

-- Singleton
if g_RMFunBotsManager == nil then
	---@type RMFunBotsManager
	g_RMFunBotsManager = RMFunBotsManager()
end

return g_RMFunBotsManager
