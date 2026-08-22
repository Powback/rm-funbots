---@class PlayerCommandHandler
---@overload fun():PlayerCommandHandler
PlayerCommandHandler = class('PlayerCommandHandler')

---@type Logger
local m_Logger = Logger("PlayerCommandHandler", true)

-- Load utilities
local m_Utilities = require('Shared/Utilities')

-- Command definitions with execution handlers
local CommandDefinitions = {
	-- Movement
	follow_me = {
		name = "Follow Me",
		category = "movement",
		handler = "HandleFollowMe",
		responses = { "Following", "Right behind you", "On your six", "Moving to you" },
	},
	move_to = {
		name = "Move To",
		category = "movement",
		handler = "HandleMoveTo",
		responses = { "Moving", "On the way", "Moving to position", "Roger, moving" },
	},
	hold_position = {
		name = "Hold Position",
		category = "movement",
		handler = "HandleHoldPosition",
		responses = { "Holding", "Holding position", "Staying put", "In position" },
	},
	fall_back = {
		name = "Fall Back",
		category = "movement",
		handler = "HandleFallBack",
		responses = { "Falling back", "Pulling back", "Retreating", "Moving back" },
	},
	regroup = {
		name = "Regroup",
		category = "movement",
		handler = "HandleRegroup",
		responses = { "Regrouping", "Forming up", "Coming to you" },
	},

	-- Combat
	attack = {
		name = "Attack",
		category = "combat",
		handler = "HandleAttack",
		responses = { "Attacking", "Engaging", "Moving to attack", "Going in" },
	},
	defend = {
		name = "Defend",
		category = "combat",
		handler = "HandleDefend",
		responses = { "Defending", "Setting up defense", "Holding the line" },
	},
	suppress = {
		name = "Suppress",
		category = "combat",
		handler = "HandleSuppress",
		responses = { "Suppressing", "Laying down fire", "Covering fire" },
	},
	cease_fire = {
		name = "Cease Fire",
		category = "combat",
		handler = "HandleCeaseFire",
		responses = { "Ceasing fire", "Holding fire", "Weapons cold" },
	},
	open_fire = {
		name = "Open Fire",
		category = "combat",
		handler = "HandleOpenFire",
		responses = { "Weapons free", "Engaging", "Opening fire" },
	},

	-- Formation
	form_column = {
		name = "Column Formation",
		category = "formation",
		handler = "HandleFormation",
		params = { formation = "column" },
		responses = { "Forming column", "Column formation" },
	},
	form_line = {
		name = "Line Formation",
		category = "formation",
		handler = "HandleFormation",
		params = { formation = "line" },
		responses = { "Forming line", "Line abreast" },
	},
	form_wedge = {
		name = "Wedge Formation",
		category = "formation",
		handler = "HandleFormation",
		params = { formation = "wedge" },
		responses = { "Wedge formation", "Forming wedge" },
	},
	form_diamond = {
		name = "Diamond Formation",
		category = "formation",
		handler = "HandleFormation",
		params = { formation = "diamond" },
		responses = { "Diamond formation", "Forming diamond" },
	},
	spread_out = {
		name = "Spread Out",
		category = "formation",
		handler = "HandleSpacing",
		params = { spacing = "wide" },
		responses = { "Spreading out", "Increasing spacing" },
	},
	tighten_up = {
		name = "Tighten Up",
		category = "formation",
		handler = "HandleSpacing",
		params = { spacing = "tight" },
		responses = { "Tightening up", "Closing formation" },
	},

	-- Tactical
	flank_left = {
		name = "Flank Left",
		category = "tactical",
		handler = "HandleFlank",
		params = { direction = "left" },
		responses = { "Flanking left", "Moving left", "Going around left" },
	},
	flank_right = {
		name = "Flank Right",
		category = "tactical",
		handler = "HandleFlank",
		params = { direction = "right" },
		responses = { "Flanking right", "Moving right", "Going around right" },
	},
	ambush = {
		name = "Set Ambush",
		category = "tactical",
		handler = "HandleAmbush",
		responses = { "Setting up ambush", "Moving to ambush position", "Ready to ambush" },
	},
	breach = {
		name = "Breach & Clear",
		category = "tactical",
		handler = "HandleBreach",
		responses = { "Breaching", "Stack up", "Ready to breach" },
	},
	bounding = {
		name = "Bounding Overwatch",
		category = "tactical",
		handler = "HandleBounding",
		responses = { "Bounding", "Cover and move", "Alternating" },
	},
	patrol = {
		name = "Patrol Area",
		category = "tactical",
		handler = "HandlePatrol",
		responses = { "Patrolling", "Starting patrol", "Area patrol" },
	},
}

function PlayerCommandHandler:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("PlayerCommandHandler initialized")
end

function PlayerCommandHandler:RegisterVars()
	-- Active commands per squad
	---@type table<string, ActiveCommand>
	self.m_ActiveCommands = {}

	-- Command history for context
	---@type CommandHistoryEntry[]
	self.m_CommandHistory = {}
	self.m_MaxHistorySize = 50
end

---@class ActiveCommand
---@field commandId string
---@field issuer Player
---@field target string "all" or bot name
---@field position Vec3|nil
---@field startTime number
---@field expiresAt number|nil

---@class CommandHistoryEntry
---@field commandId string
---@field issuerName string
---@field teamId integer
---@field squadId integer
---@field timestamp number

function PlayerCommandHandler:RegisterEvents()
	NetEvents:Subscribe('RMFunBots:PlayerCommand', self, self.OnPlayerCommand)
	NetEvents:Subscribe('RMFunBots:RequestSquadBots', self, self.OnRequestSquadBots)
end

-- =============================================
-- Command Reception
-- =============================================

---Handle player command from client
---@param p_Player Player
---@param p_Data table
function PlayerCommandHandler:OnPlayerCommand(p_Player, p_Data)
	if not p_Player then
		return
	end

	local s_CommandId = p_Data.command
	local s_Target = p_Data.target or "all"
	local s_Position = nil

	if p_Data.position then
		s_Position = Vec3(p_Data.position.x, p_Data.position.y, p_Data.position.z)
	end

	m_Logger:Write("Command from " .. p_Player.name .. ": " .. s_CommandId ..
		" target=" .. s_Target)

	-- Validate command
	local s_Definition = CommandDefinitions[s_CommandId]
	if not s_Definition then
		m_Logger:Warning("Unknown command: " .. s_CommandId)
		return
	end

	-- Check if player can issue commands
	if not self:CanPlayerCommand(p_Player) then
		m_Logger:Write("Player cannot issue commands: " .. p_Player.name)
		return
	end

	-- Get target bots
	local s_Bots = self:GetTargetBots(p_Player, s_Target)
	if #s_Bots == 0 then
		m_Logger:Write("No valid targets for command")
		return
	end

	-- Execute command
	local s_Success = self:ExecuteCommand(s_CommandId, s_Definition, p_Player, s_Bots, s_Position)

	if s_Success then
		-- Send acknowledgments
		self:SendAcknowledgments(p_Player, s_Bots, s_Definition)

		-- Store in history
		self:AddToHistory(s_CommandId, p_Player)

		-- Store active command
		local s_SquadKey = self:GetSquadKey(p_Player.teamId, p_Player.squadId)
		self.m_ActiveCommands[s_SquadKey] = {
			commandId = s_CommandId,
			issuer = p_Player,
			target = s_Target,
			position = s_Position,
			startTime = SharedUtils:GetTimeMS(),
			expiresAt = nil, -- Some commands might expire
		}
	end
end

---Check if player can issue commands
---@param p_Player Player
---@return boolean
function PlayerCommandHandler:CanPlayerCommand(p_Player)
	-- Squad leaders can always command
	if p_Player.isSquadLeader then
		return true
	end

	-- Check if in a valid squad
	if not p_Player.squadId or p_Player.squadId <= 0 then
		return false
	end

	-- Allow teammates to issue some commands (configurable)
	-- For now, allow all squad members
	return true
end

---Get target bots for command
---@param p_Player Player
---@param p_Target string
---@return Bot[]
function PlayerCommandHandler:GetTargetBots(p_Player, p_Target)
	local s_Bots = {}

	if p_Target == "all" then
		-- All bots in player's squad
		s_Bots = m_Utilities:GetBotsInSquad(p_Player.teamId, p_Player.squadId)
	else
		-- Specific bot by name
		local s_AllBots = m_Utilities:GetBotsInSquad(p_Player.teamId, p_Player.squadId)
		for _, l_Bot in ipairs(s_AllBots) do
			if l_Bot.m_Player and l_Bot.m_Player.name == p_Target then
				s_Bots[1] = l_Bot
				break
			end
		end
	end

	return s_Bots
end

-- =============================================
-- Command Execution
-- =============================================

---Execute a command
---@param p_CommandId string
---@param p_Definition table
---@param p_Player Player
---@param p_Bots Bot[]
---@param p_Position Vec3|nil
---@return boolean
function PlayerCommandHandler:ExecuteCommand(p_CommandId, p_Definition, p_Player, p_Bots, p_Position)
	local s_Handler = p_Definition.handler
	local s_Params = p_Definition.params or {}

	-- Get player position/direction for relative commands
	local s_PlayerPos = nil
	local s_PlayerDir = nil
	if p_Player.soldier then
		s_PlayerPos = p_Player.soldier.worldTransform.trans
		s_PlayerDir = p_Player.soldier.worldTransform.forward
	end

	-- Call the appropriate handler
	if s_Handler == "HandleFollowMe" then
		return self:HandleFollowMe(p_Bots, p_Player)
	elseif s_Handler == "HandleMoveTo" then
		return self:HandleMoveTo(p_Bots, p_Position)
	elseif s_Handler == "HandleHoldPosition" then
		return self:HandleHoldPosition(p_Bots)
	elseif s_Handler == "HandleFallBack" then
		return self:HandleFallBack(p_Bots, s_PlayerPos)
	elseif s_Handler == "HandleRegroup" then
		return self:HandleRegroup(p_Bots, s_PlayerPos)
	elseif s_Handler == "HandleAttack" then
		return self:HandleAttack(p_Bots, p_Position)
	elseif s_Handler == "HandleDefend" then
		return self:HandleDefend(p_Bots, p_Position or s_PlayerPos)
	elseif s_Handler == "HandleSuppress" then
		return self:HandleSuppress(p_Bots, p_Position)
	elseif s_Handler == "HandleCeaseFire" then
		return self:HandleCeaseFire(p_Bots)
	elseif s_Handler == "HandleOpenFire" then
		return self:HandleOpenFire(p_Bots)
	elseif s_Handler == "HandleFormation" then
		return self:HandleFormation(p_Bots, s_Params.formation, s_PlayerPos, s_PlayerDir)
	elseif s_Handler == "HandleSpacing" then
		return self:HandleSpacing(p_Bots, s_Params.spacing)
	elseif s_Handler == "HandleFlank" then
		return self:HandleFlank(p_Bots, s_Params.direction, p_Position or s_PlayerPos)
	elseif s_Handler == "HandleAmbush" then
		return self:HandleAmbush(p_Bots, p_Position, s_PlayerDir)
	elseif s_Handler == "HandleBreach" then
		return self:HandleBreach(p_Bots, p_Position, s_PlayerDir)
	elseif s_Handler == "HandleBounding" then
		return self:HandleBounding(p_Bots, p_Position or s_PlayerPos, s_PlayerDir)
	elseif s_Handler == "HandlePatrol" then
		return self:HandlePatrol(p_Bots, p_Position)
	end

	return false
end

-- =============================================
-- Individual Command Handlers
-- =============================================

---Follow the commanding player
---@param p_Bots Bot[]
---@param p_Player Player
---@return boolean
function PlayerCommandHandler:HandleFollowMe(p_Bots, p_Player)
	for _, l_Bot in ipairs(p_Bots) do
		l_Bot.m_FollowTarget = p_Player
		l_Bot.m_TacticalTask = "follow"
		l_Bot.m_HoldPosition = false
	end
	return true
end

---Move to position
---@param p_Bots Bot[]
---@param p_Position Vec3
---@return boolean
function PlayerCommandHandler:HandleMoveTo(p_Bots, p_Position)
	if not p_Position then
		return false
	end

	for _, l_Bot in ipairs(p_Bots) do
		l_Bot.m_MoveTarget = p_Position
		l_Bot.m_TacticalTask = "move"
		l_Bot.m_FollowTarget = nil
		l_Bot.m_HoldPosition = false
	end
	return true
end

---Hold current position
---@param p_Bots Bot[]
---@return boolean
function PlayerCommandHandler:HandleHoldPosition(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		l_Bot.m_HoldPosition = true
		l_Bot.m_TacticalTask = "hold"
		l_Bot.m_FollowTarget = nil
		l_Bot.m_MoveTarget = nil
	end
	return true
end

---Fall back from current position
---@param p_Bots Bot[]
---@param p_PlayerPos Vec3|nil
---@return boolean
function PlayerCommandHandler:HandleFallBack(p_Bots, p_PlayerPos)
	for _, l_Bot in ipairs(p_Bots) do
		l_Bot.m_FallingBack = true
		l_Bot.m_TacticalTask = "fallback"

		-- Calculate fallback direction (toward player or behind current position)
		if l_Bot.m_Player and l_Bot.m_Player.soldier then
			local s_BotPos = l_Bot.m_Player.soldier.worldTransform.trans
			local s_FallbackDir = nil

			if p_PlayerPos then
				s_FallbackDir = m_Utilities:GetDirection(s_BotPos, p_PlayerPos)
			else
				-- Fall back in reverse of facing direction
				local s_Forward = l_Bot.m_Player.soldier.worldTransform.forward
				s_FallbackDir = Vec3(-s_Forward.x, 0, -s_Forward.z)
			end

			l_Bot.m_MoveTarget = Vec3(
				s_BotPos.x + s_FallbackDir.x * 30,
				s_BotPos.y,
				s_BotPos.z + s_FallbackDir.z * 30
			)
		end
	end
	return true
end

---Regroup at player position
---@param p_Bots Bot[]
---@param p_PlayerPos Vec3
---@return boolean
function PlayerCommandHandler:HandleRegroup(p_Bots, p_PlayerPos)
	if not p_PlayerPos then
		return false
	end

	for i, l_Bot in ipairs(p_Bots) do
		-- Spread around player position
		local s_Angle = (i / #p_Bots) * math.pi * 2
		local s_Offset = 3 + i -- Increasing radius
		l_Bot.m_MoveTarget = Vec3(
			p_PlayerPos.x + math.cos(s_Angle) * s_Offset,
			p_PlayerPos.y,
			p_PlayerPos.z + math.sin(s_Angle) * s_Offset
		)
		l_Bot.m_TacticalTask = "regroup"
		l_Bot.m_FollowTarget = nil
		l_Bot.m_HoldPosition = false
	end
	return true
end

---Attack target position
---@param p_Bots Bot[]
---@param p_Position Vec3
---@return boolean
function PlayerCommandHandler:HandleAttack(p_Bots, p_Position)
	if not p_Position then
		return false
	end

	-- Dispatch to TacticsManager
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		Events:Dispatch('RMFunBots:SquadOrderReceived', s_TeamId, s_SquadId, "assault", {
			target = p_Position,
		})
	end

	for _, l_Bot in ipairs(p_Bots) do
		l_Bot.m_AssaultTarget = p_Position
		l_Bot.m_TacticalTask = "assault"
		l_Bot._Shoot = true
	end
	return true
end

---Defend position
---@param p_Bots Bot[]
---@param p_Position Vec3
---@return boolean
function PlayerCommandHandler:HandleDefend(p_Bots, p_Position)
	if not p_Position then
		return false
	end

	-- Dispatch to TacticsManager
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		Events:Dispatch('RMFunBots:SquadOrderReceived', s_TeamId, s_SquadId, "defend", {
			position = p_Position,
		})
	end

	-- Position bots around defense point
	for i, l_Bot in ipairs(p_Bots) do
		local s_Angle = (i / #p_Bots) * math.pi * 2
		local s_Radius = 8
		l_Bot.m_MoveTarget = Vec3(
			p_Position.x + math.cos(s_Angle) * s_Radius,
			p_Position.y,
			p_Position.z + math.sin(s_Angle) * s_Radius
		)
		l_Bot.m_TacticalTask = "defend"
		l_Bot.m_HoldPosition = true
	end
	return true
end

---Suppress target area
---@param p_Bots Bot[]
---@param p_Position Vec3
---@return boolean
function PlayerCommandHandler:HandleSuppress(p_Bots, p_Position)
	if not p_Position then
		return false
	end

	-- Use SuppressionManager
	local s_Success, s_SuppressionManager = pcall(function()
		return require('AI/Tactics/SuppressionManager')
	end)

	if s_Success and s_SuppressionManager then
		for _, l_Bot in ipairs(p_Bots) do
			s_SuppressionManager:StartSuppressiveFire(l_Bot, p_Position, 5.0)
			l_Bot.m_TacticalTask = "suppress"
		end
	end
	return true
end

---Cease fire
---@param p_Bots Bot[]
---@return boolean
function PlayerCommandHandler:HandleCeaseFire(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		l_Bot._Shoot = false
		l_Bot.m_HoldFire = true
		l_Bot.m_TacticalTask = "hold_fire"
	end
	return true
end

---Open fire freely
---@param p_Bots Bot[]
---@return boolean
function PlayerCommandHandler:HandleOpenFire(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		l_Bot._Shoot = true
		l_Bot.m_HoldFire = false
		l_Bot.m_TacticalTask = nil
	end
	return true
end

---Set formation
---@param p_Bots Bot[]
---@param p_Formation string
---@param p_CenterPos Vec3
---@param p_Direction Vec3
---@return boolean
function PlayerCommandHandler:HandleFormation(p_Bots, p_Formation, p_CenterPos, p_Direction)
	if not p_CenterPos or not p_Direction then
		return false
	end

	local s_Positions = m_Utilities:GetFormationPositions(p_CenterPos, p_Direction, p_Formation, #p_Bots, 5)

	for i, l_Bot in ipairs(p_Bots) do
		if s_Positions[i] then
			l_Bot.m_FormationPosition = s_Positions[i]
			l_Bot.m_TacticalTask = "formation"
		end
	end
	return true
end

---Adjust spacing
---@param p_Bots Bot[]
---@param p_Spacing string "wide" or "tight"
---@return boolean
function PlayerCommandHandler:HandleSpacing(p_Bots, p_Spacing)
	local s_SpacingValue = p_Spacing == "wide" and 10 or 3

	for _, l_Bot in ipairs(p_Bots) do
		l_Bot.m_FormationSpacing = s_SpacingValue
	end
	return true
end

---Flank maneuver
---@param p_Bots Bot[]
---@param p_Direction string "left" or "right"
---@param p_TargetPos Vec3
---@return boolean
function PlayerCommandHandler:HandleFlank(p_Bots, p_Direction, p_TargetPos)
	-- Dispatch to TacticsManager
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		Events:Dispatch('RMFunBots:SquadOrderReceived', s_TeamId, s_SquadId, "flank_" .. p_Direction, {
			target = p_TargetPos,
		})
	end
	return true
end

---Set up ambush
---@param p_Bots Bot[]
---@param p_Position Vec3
---@param p_Direction Vec3
---@return boolean
function PlayerCommandHandler:HandleAmbush(p_Bots, p_Position, p_Direction)
	if not p_Position then
		return false
	end

	-- Dispatch to AmbushSystem
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		local s_Success, s_AmbushSystem = pcall(function()
			return require('AI/Tactics/AmbushSystem')
		end)

		if s_Success and s_AmbushSystem then
			s_AmbushSystem:SetupAmbush(s_TeamId, s_SquadId, p_Position, p_Direction or Vec3(0, 0, 1))
		end
	end
	return true
end

---Breach and clear
---@param p_Bots Bot[]
---@param p_Position Vec3
---@param p_Direction Vec3
---@return boolean
function PlayerCommandHandler:HandleBreach(p_Bots, p_Position, p_Direction)
	if not p_Position then
		return false
	end

	-- Dispatch to RoomClearing
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		local s_Success, s_RoomClearing = pcall(function()
			return require('AI/Tactics/RoomClearing')
		end)

		if s_Success and s_RoomClearing then
			s_RoomClearing:StartClearing(s_TeamId, s_SquadId, p_Position, p_Direction or Vec3(0, 0, 1))
		end
	end
	return true
end

---Bounding overwatch movement
---@param p_Bots Bot[]
---@param p_TargetPos Vec3
---@param p_Direction Vec3
---@return boolean
function PlayerCommandHandler:HandleBounding(p_Bots, p_TargetPos, p_Direction)
	if not p_TargetPos then
		return false
	end

	-- Dispatch to BoundingOverwatch
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		local s_Success, s_BoundingOverwatch = pcall(function()
			return require('AI/Tactics/BoundingOverwatch')
		end)

		if s_Success and s_BoundingOverwatch then
			s_BoundingOverwatch:StartManeuver(s_TeamId, s_SquadId, p_TargetPos, "successive")
		end
	end
	return true
end

---Start patrol
---@param p_Bots Bot[]
---@param p_Position Vec3
---@return boolean
function PlayerCommandHandler:HandlePatrol(p_Bots, p_Position)
	-- Dispatch to PatrolSystem
	if #p_Bots > 0 and p_Bots[1].m_Player then
		local s_TeamId = p_Bots[1].m_Player.teamId
		local s_SquadId = p_Bots[1].m_Player.squadId

		local s_Success, s_PatrolSystem = pcall(function()
			return require('AI/Tactics/PatrolSystem')
		end)

		if s_Success and s_PatrolSystem then
			s_PatrolSystem:StartPatrol(s_TeamId, s_SquadId, "area", nil, p_Position, 30, "alert")
		end
	end
	return true
end

-- =============================================
-- Acknowledgments
-- =============================================

---Send acknowledgments to commanding player
---@param p_Player Player
---@param p_Bots Bot[]
---@param p_Definition table
function PlayerCommandHandler:SendAcknowledgments(p_Player, p_Bots, p_Definition)
	local s_Responses = p_Definition.responses

	-- Have one or two bots acknowledge
	local s_AckCount = math.min(2, #p_Bots)

	for i = 1, s_AckCount do
		local l_Bot = p_Bots[i]
		if l_Bot and l_Bot.m_Player then
			local s_Response = s_Responses[math.random(1, #s_Responses)]

			-- Send ack to player
			NetEvents:SendTo('RMFunBots:CommandAck', p_Player, {
				botName = l_Bot.m_Player.name,
				response = s_Response,
			})

			-- Also queue TTS if voice is enabled
			local s_Success, s_VoiceBridge = pcall(function()
				return require('Voice/VoiceBridge')
			end)

			if s_Success and s_VoiceBridge then
				s_VoiceBridge:QueueBotSpeech(l_Bot, s_Response, p_Player)
			end
		end
	end
end

-- =============================================
-- Squad Bot Info
-- =============================================

---Handle request for squad bots info
---@param p_Player Player
function PlayerCommandHandler:OnRequestSquadBots(p_Player)
	if not p_Player or not p_Player.squadId then
		return
	end

	local s_Bots = m_Utilities:GetBotsInSquad(p_Player.teamId, p_Player.squadId)
	local s_BotInfo = {}

	for i, l_Bot in ipairs(s_Bots) do
		if l_Bot.m_Player then
			s_BotInfo[#s_BotInfo + 1] = {
				name = l_Bot.m_Player.name,
				displayName = self:GetBotDisplayName(l_Bot, i),
				kit = l_Bot.m_Kit or "unknown",
				status = l_Bot.m_TacticalTask or "idle",
			}
		end
	end

	NetEvents:SendTo('RMFunBots:SquadBotsUpdate', p_Player, {
		bots = s_BotInfo,
	})
end

---Get display name for bot
---@param p_Bot Bot
---@param p_Index integer
---@return string
function PlayerCommandHandler:GetBotDisplayName(p_Bot, p_Index)
	-- NATO phonetic alphabet
	local s_Phonetic = {
		"Alpha", "Bravo", "Charlie", "Delta", "Echo",
		"Foxtrot", "Golf", "Hotel", "India", "Juliet",
	}

	if p_Index <= #s_Phonetic then
		return s_Phonetic[p_Index]
	end

	return p_Bot.m_Player.name
end

-- =============================================
-- Utility
-- =============================================

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function PlayerCommandHandler:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Add command to history
---@param p_CommandId string
---@param p_Player Player
function PlayerCommandHandler:AddToHistory(p_CommandId, p_Player)
	table.insert(self.m_CommandHistory, 1, {
		commandId = p_CommandId,
		issuerName = p_Player.name,
		teamId = p_Player.teamId,
		squadId = p_Player.squadId,
		timestamp = SharedUtils:GetTimeMS(),
	})

	while #self.m_CommandHistory > self.m_MaxHistorySize do
		table.remove(self.m_CommandHistory)
	end
end

-- Singleton
if g_PlayerCommandHandler == nil then
	---@type PlayerCommandHandler
	g_PlayerCommandHandler = PlayerCommandHandler()
end

return g_PlayerCommandHandler
