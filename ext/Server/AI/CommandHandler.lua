---@class CommandHandler
---@overload fun():CommandHandler
CommandHandler = class('CommandHandler')

---@type Logger
local m_Logger = Logger("CommandHandler", true)

-- Command types from RM TacRose
local CommandType = {
	-- Movement commands
	FollowMe = "follow_me",
	HoldPosition = "hold_position",
	MoveOut = "move_out",
	GetIn = "get_in",
	GetOut = "get_out",

	-- Combat commands
	Attack = "attack",
	Defend = "defend",
	CeaseFire = "cease_fire",
	OpenFire = "open_fire",
	Suppress = "suppress",

	-- Information/requests
	RequestMedic = "request_medic",
	RequestAmmo = "request_ammo",
	RequestPickup = "request_pickup",
	EnemySpotted = "enemy_spotted",
	NeedBackup = "need_backup",

	-- Tactical
	FlankLeft = "flank_left",
	FlankRight = "flank_right",
	GoAround = "go_around",
	CoverMe = "cover_me",

	-- Affirmative/Negative
	Affirmative = "affirmative",
	Negative = "negative",
	Copy = "copy"
}

-- Response types for bot acknowledgments
local ResponseType = {
	Acknowledge = "acknowledge",
	Wilco = "wilco",
	CantDo = "cant_do",
	Negative = "negative",
	CopyThat = "copy_that",
	Moving = "moving",
	Engaging = "engaging",
	Holding = "holding"
}

function CommandHandler:__init()
	self:RegisterVars()
	self:RegisterEvents()
end

function CommandHandler:RegisterVars()
	-- Track pending commands per squad
	self.m_PendingCommands = {}
	-- Track bot acknowledgments
	self.m_BotResponses = {}
	-- Voice response queue (for future TTS integration)
	self.m_VoiceQueue = {}
end

function CommandHandler:RegisterEvents()
	-- Listen for TacRose commands from players
	NetEvents:Subscribe('TacRose:Command', self, self.OnTacRoseCommand)

	-- Listen for direct voice commands (future integration)
	Events:Subscribe('Voice:Command', self, self.OnVoiceCommand)

	-- Listen for SL marker commands
	Events:Subscribe('SLMarker:SetBySL', self, self.OnSLMarkerSet)
end

-- =============================================
-- Command Processing
-- =============================================

---Handle TacRose command from a player
---@param p_Player Player
---@param p_CommandType string
---@param p_TargetPosition Vec3|nil
---@param p_TargetPlayer Player|nil
function CommandHandler:OnTacRoseCommand(p_Player, p_CommandType, p_TargetPosition, p_TargetPlayer)
	if not p_Player then
		return
	end

	local s_TeamId = p_Player.teamId
	local s_SquadId = p_Player.squadId

	-- Only process commands from squad members
	if s_SquadId == 0 or s_SquadId == nil then
		return
	end

	m_Logger:Write("TacRose command from " .. p_Player.name .. ": " .. p_CommandType)

	-- Check if player is squad leader (only SL commands affect the whole squad)
	local s_IsSquadLeader = p_Player.isSquadLeader

	if s_IsSquadLeader then
		-- Process as squad-wide command
		self:ProcessSquadCommand(s_TeamId, s_SquadId, p_CommandType, p_TargetPosition, p_Player)
	else
		-- Process as individual request
		self:ProcessIndividualCommand(s_TeamId, s_SquadId, p_CommandType, p_TargetPosition, p_Player)
	end
end

---Process a squad-wide command from squad leader
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_CommandType string
---@param p_TargetPosition Vec3|nil
---@param p_Commander Player
function CommandHandler:ProcessSquadCommand(p_TeamId, p_SquadId, p_CommandType, p_TargetPosition, p_Commander)
	local s_Bots = self:GetBotsInSquad(p_TeamId, p_SquadId)

	if #s_Bots == 0 then
		return
	end

	-- Create command object
	local s_Command = {
		type = p_CommandType,
		position = p_TargetPosition,
		commander = p_Commander,
		timestamp = SharedUtils:GetTimeMS(),
		squadId = p_SquadId,
		teamId = p_TeamId
	}

	-- Process based on command type
	if p_CommandType == CommandType.FollowMe then
		self:ExecuteFollowMe(s_Bots, p_Commander)

	elseif p_CommandType == CommandType.HoldPosition then
		self:ExecuteHoldPosition(s_Bots)

	elseif p_CommandType == CommandType.MoveOut then
		self:ExecuteMoveOut(s_Bots, p_TargetPosition)

	elseif p_CommandType == CommandType.Attack then
		self:ExecuteAttack(s_Bots, p_TargetPosition)

	elseif p_CommandType == CommandType.Defend then
		self:ExecuteDefend(s_Bots, p_TargetPosition)

	elseif p_CommandType == CommandType.CeaseFire then
		self:ExecuteCeaseFire(s_Bots)

	elseif p_CommandType == CommandType.OpenFire then
		self:ExecuteOpenFire(s_Bots)

	elseif p_CommandType == CommandType.Suppress then
		self:ExecuteSuppress(s_Bots, p_TargetPosition)

	elseif p_CommandType == CommandType.FlankLeft then
		self:ExecuteFlank(s_Bots, p_TargetPosition, "left")

	elseif p_CommandType == CommandType.FlankRight then
		self:ExecuteFlank(s_Bots, p_TargetPosition, "right")

	elseif p_CommandType == CommandType.GetIn then
		self:ExecuteGetInVehicle(s_Bots, p_TargetPosition)

	elseif p_CommandType == CommandType.GetOut then
		self:ExecuteGetOutVehicle(s_Bots)
	end

	-- Queue acknowledgment responses
	self:QueueSquadResponse(s_Bots, ResponseType.Wilco)
end

---Process an individual request (non-SL player)
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_CommandType string
---@param p_TargetPosition Vec3|nil
---@param p_Requester Player
function CommandHandler:ProcessIndividualCommand(p_TeamId, p_SquadId, p_CommandType, p_TargetPosition, p_Requester)
	local s_Bots = self:GetBotsInSquad(p_TeamId, p_SquadId)

	if #s_Bots == 0 then
		return
	end

	-- Only certain commands work for non-SL
	if p_CommandType == CommandType.RequestMedic then
		self:HandleMedicRequest(s_Bots, p_Requester)

	elseif p_CommandType == CommandType.RequestAmmo then
		self:HandleAmmoRequest(s_Bots, p_Requester)

	elseif p_CommandType == CommandType.NeedBackup then
		self:HandleBackupRequest(s_Bots, p_Requester)

	elseif p_CommandType == CommandType.CoverMe then
		self:HandleCoverRequest(s_Bots, p_Requester)

	elseif p_CommandType == CommandType.EnemySpotted then
		self:HandleEnemySpotted(s_Bots, p_TargetPosition, p_Requester)
	end
end

-- =============================================
-- Command Execution Functions
-- =============================================

---Execute follow me command
---@param p_Bots Bot[]
---@param p_Leader Player
function CommandHandler:ExecuteFollowMe(p_Bots, p_Leader)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			-- Set bot to follow the leader
			l_Bot.m_SquadTask = "follow_leader"
			l_Bot.m_FollowTarget = p_Leader

			-- Try to set the bot state if FunBots supports it
			if l_Bot.SetVarsWay then
				l_Bot:SetVarsWay(p_Leader, false, 0, 0, false)
			end
		end
	end

	m_Logger:Write("Bots executing FollowMe command")
end

---Execute hold position command
---@param p_Bots Bot[]
function CommandHandler:ExecuteHoldPosition(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player and l_Bot.m_Player.soldier then
			l_Bot.m_SquadTask = "hold_position"
			l_Bot.m_HoldPosition = l_Bot.m_Player.soldier.worldTransform.trans:Clone()

			-- Set to static movement mode if available
			if l_Bot.SetMoveMode then
				l_Bot:SetMoveMode(0) -- BotMoveModes.Standstill
			end
		end
	end

	m_Logger:Write("Bots executing HoldPosition command")
end

---Execute move out command
---@param p_Bots Bot[]
---@param p_TargetPosition Vec3|nil
function CommandHandler:ExecuteMoveOut(p_Bots, p_TargetPosition)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "move_to_position"

			if p_TargetPosition then
				l_Bot.m_MoveTarget = p_TargetPosition
			end
		end
	end

	m_Logger:Write("Bots executing MoveOut command")
end

---Execute attack command
---@param p_Bots Bot[]
---@param p_TargetPosition Vec3|nil
function CommandHandler:ExecuteAttack(p_Bots, p_TargetPosition)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "attack"
			l_Bot.m_AttackTarget = p_TargetPosition
			l_Bot._Shoot = true -- Enable shooting

			-- Set aggressive behavior
			if l_Bot.m_ActiveMoveMode ~= nil then
				-- Set to paths mode for movement
				l_Bot.m_ActiveMoveMode = 1 -- BotMoveModes.Paths
			end
		end
	end

	m_Logger:Write("Bots executing Attack command")
end

---Execute defend command
---@param p_Bots Bot[]
---@param p_TargetPosition Vec3|nil
function CommandHandler:ExecuteDefend(p_Bots, p_TargetPosition)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "defend"
			l_Bot.m_DefendPosition = p_TargetPosition
			l_Bot._Shoot = true -- Enable shooting for defense
		end
	end

	m_Logger:Write("Bots executing Defend command")
end

---Execute cease fire command
---@param p_Bots Bot[]
function CommandHandler:ExecuteCeaseFire(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "cease_fire"
			l_Bot._Shoot = false -- Disable shooting
		end
	end

	m_Logger:Write("Bots executing CeaseFire command")
end

---Execute open fire command
---@param p_Bots Bot[]
function CommandHandler:ExecuteOpenFire(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "open_fire"
			l_Bot._Shoot = true -- Enable shooting
		end
	end

	m_Logger:Write("Bots executing OpenFire command")
end

---Execute suppress command
---@param p_Bots Bot[]
---@param p_TargetPosition Vec3|nil
function CommandHandler:ExecuteSuppress(p_Bots, p_TargetPosition)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "suppress"
			l_Bot.m_SuppressTarget = p_TargetPosition
			l_Bot._Shoot = true
		end
	end

	m_Logger:Write("Bots executing Suppress command")
end

---Execute flank command
---@param p_Bots Bot[]
---@param p_TargetPosition Vec3|nil
---@param p_Direction string "left" or "right"
function CommandHandler:ExecuteFlank(p_Bots, p_TargetPosition, p_Direction)
	-- Split bots - some flank, some provide cover
	local s_FlankCount = math.ceil(#p_Bots / 2)

	for l_Index, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			if l_Index <= s_FlankCount then
				l_Bot.m_SquadTask = "flank_" .. p_Direction
				l_Bot.m_FlankTarget = p_TargetPosition
			else
				l_Bot.m_SquadTask = "cover_flank"
				l_Bot.m_CoverPosition = p_TargetPosition
			end
			l_Bot._Shoot = true
		end
	end

	m_Logger:Write("Bots executing Flank " .. p_Direction .. " command")
end

---Execute get in vehicle command
---@param p_Bots Bot[]
---@param p_VehiclePosition Vec3|nil
function CommandHandler:ExecuteGetInVehicle(p_Bots, p_VehiclePosition)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_SquadTask = "enter_vehicle"
			l_Bot.m_VehicleTarget = p_VehiclePosition
		end
	end

	m_Logger:Write("Bots executing GetIn command")
end

---Execute get out vehicle command
---@param p_Bots Bot[]
function CommandHandler:ExecuteGetOutVehicle(p_Bots)
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player and l_Bot.m_Player.controlledControllable then
			l_Bot.m_SquadTask = "exit_vehicle"

			-- Try to exit the vehicle
			if l_Bot._ExitVehicle then
				l_Bot:_ExitVehicle()
			end
		end
	end

	m_Logger:Write("Bots executing GetOut command")
end

-- =============================================
-- Individual Request Handlers
-- =============================================

---Handle medic request from a player
---@param p_Bots Bot[]
---@param p_Requester Player
function CommandHandler:HandleMedicRequest(p_Bots, p_Requester)
	-- Find a medic bot
	local s_MedicBot = nil

	for _, l_Bot in ipairs(p_Bots) do
		-- Check if bot has medic kit
		if l_Bot.m_Kit and l_Bot.m_Kit == "Medic" then
			s_MedicBot = l_Bot
			break
		end
	end

	if s_MedicBot then
		s_MedicBot.m_SquadTask = "heal_target"
		s_MedicBot.m_HealTarget = p_Requester

		self:QueueBotResponse(s_MedicBot, ResponseType.Moving, "Moving to heal")
	end

	m_Logger:Write("Medic request from " .. p_Requester.name)
end

---Handle ammo request from a player
---@param p_Bots Bot[]
---@param p_Requester Player
function CommandHandler:HandleAmmoRequest(p_Bots, p_Requester)
	-- Find a support bot
	local s_SupportBot = nil

	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Kit and (l_Bot.m_Kit == "Support" or l_Bot.m_Kit == "AutomaticRifleman") then
			s_SupportBot = l_Bot
			break
		end
	end

	if s_SupportBot then
		s_SupportBot.m_SquadTask = "resupply_target"
		s_SupportBot.m_ResupplyTarget = p_Requester

		self:QueueBotResponse(s_SupportBot, ResponseType.Moving, "Bringing ammo")
	end

	m_Logger:Write("Ammo request from " .. p_Requester.name)
end

---Handle backup request from a player
---@param p_Bots Bot[]
---@param p_Requester Player
function CommandHandler:HandleBackupRequest(p_Bots, p_Requester)
	-- Send nearby bots to assist
	local s_AssignedCount = 0
	local s_MaxBackup = 2

	for _, l_Bot in ipairs(p_Bots) do
		if s_AssignedCount >= s_MaxBackup then
			break
		end

		-- Don't reassign bots with critical tasks
		if l_Bot.m_SquadTask ~= "heal_target" then
			l_Bot.m_SquadTask = "backup"
			l_Bot.m_BackupTarget = p_Requester
			s_AssignedCount = s_AssignedCount + 1
		end
	end

	if s_AssignedCount > 0 then
		m_Logger:Write(s_AssignedCount .. " bots responding to backup request")
	end
end

---Handle cover me request from a player
---@param p_Bots Bot[]
---@param p_Requester Player
function CommandHandler:HandleCoverRequest(p_Bots, p_Requester)
	-- Find nearest bot to provide cover
	local s_NearestBot = nil
	local s_NearestDistance = math.huge

	if not p_Requester.soldier then
		return
	end

	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player and l_Bot.m_Player.soldier then
			local s_Distance = l_Bot.m_Player.soldier.worldTransform.trans:Distance(
				p_Requester.soldier.worldTransform.trans
			)
			if s_Distance < s_NearestDistance then
				s_NearestDistance = s_Distance
				s_NearestBot = l_Bot
			end
		end
	end

	if s_NearestBot then
		s_NearestBot.m_SquadTask = "cover_ally"
		s_NearestBot.m_CoverTarget = p_Requester
		s_NearestBot._Shoot = true

		self:QueueBotResponse(s_NearestBot, ResponseType.CopyThat, "Covering")
	end
end

---Handle enemy spotted call
---@param p_Bots Bot[]
---@param p_EnemyPosition Vec3|nil
---@param p_Spotter Player
function CommandHandler:HandleEnemySpotted(p_Bots, p_EnemyPosition, p_Spotter)
	-- Alert all bots to the enemy location
	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			l_Bot.m_KnownEnemyPosition = p_EnemyPosition
			l_Bot.m_AlertLevel = "high"
		end
	end

	m_Logger:Write("Enemy spotted alert at position: " .. tostring(p_EnemyPosition))
end

-- =============================================
-- SL Marker Integration
-- =============================================

---Handle SL marker being set
---@param p_Player Player
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_MarkerType integer
---@param p_XPos number
---@param p_YPos number
function CommandHandler:OnSLMarkerSet(p_Player, p_TeamId, p_SquadId, p_MarkerType, p_XPos, p_YPos)
	-- The SquadAdapter handles the actual marker processing
	-- This just logs for debugging
	m_Logger:Write("SL Marker set by " .. p_Player.name .. " - type: " .. tostring(p_MarkerType))
end

-- =============================================
-- Voice Command Integration (Future)
-- =============================================

---Handle voice command (placeholder for future TTS/STT integration)
---@param p_Player Player
---@param p_CommandText string
function CommandHandler:OnVoiceCommand(p_Player, p_CommandText)
	-- This will be expanded for LLM-based command interpretation
	m_Logger:Write("Voice command received from " .. p_Player.name .. ": " .. p_CommandText)

	-- Future: Send to LLM for interpretation
	-- Future: Convert interpreted command to TacRose equivalent
	-- Future: Execute command
end

-- =============================================
-- Response System
-- =============================================

---Queue a response from the entire squad
---@param p_Bots Bot[]
---@param p_ResponseType string
function CommandHandler:QueueSquadResponse(p_Bots, p_ResponseType)
	if #p_Bots == 0 then
		return
	end

	-- Have one bot acknowledge for the squad
	local s_ResponderBot = p_Bots[1]
	self:QueueBotResponse(s_ResponderBot, p_ResponseType, nil)
end

---Queue a response from a specific bot
---@param p_Bot Bot
---@param p_ResponseType string
---@param p_Message string|nil
function CommandHandler:QueueBotResponse(p_Bot, p_ResponseType, p_Message)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_Response = {
		botName = p_Bot.m_Player.name,
		type = p_ResponseType,
		message = p_Message,
		timestamp = SharedUtils:GetTimeMS()
	}

	self.m_VoiceQueue[#self.m_VoiceQueue + 1] = s_Response

	-- Future: This will trigger TTS to speak the response
	-- For now, just log it
	local s_ResponseText = p_Message or p_ResponseType
	m_Logger:Write("Bot response: " .. p_Bot.m_Player.name .. " - " .. s_ResponseText)
end

-- =============================================
-- Utility Functions
-- =============================================

---Get all bots in a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function CommandHandler:GetBotsInSquad(p_TeamId, p_SquadId)
	local s_Bots = {}

	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return s_Bots
	end

	-- Get all players in squad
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

-- Singleton
if g_CommandHandler == nil then
	---@type CommandHandler
	g_CommandHandler = CommandHandler()
end

return g_CommandHandler
