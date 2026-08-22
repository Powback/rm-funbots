---@class VoiceBridge
---@overload fun():VoiceBridge
VoiceBridge = class('VoiceBridge')

---@type Logger
local m_Logger = Logger("VoiceBridge", true)

-- Load config
local m_Config = require('Shared/Config')

-- Voice bridge states
local BridgeState = {
	Disconnected = "disconnected",
	Connecting = "connecting",
	Connected = "connected",
	Error = "error",
}

-- TTS providers
local TTSProvider = {
	ElevenLabs = "elevenlabs",
	OpenAI = "openai",
	Local = "local",
}

-- STT providers
local STTProvider = {
	Whisper = "whisper",
	WhisperLocal = "whisper_local",
}

function VoiceBridge:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("VoiceBridge initialized")
end

function VoiceBridge:RegisterVars()
	-- Connection state
	self.m_State = BridgeState.Disconnected
	self.m_MCPEndpoint = m_Config.Voice.MCPEndpoint or "http://localhost:3001"

	-- TTS settings
	self.m_TTSProvider = TTSProvider.ElevenLabs
	self.m_TTSVoices = {} -- [voiceId] = voiceName

	-- STT settings
	self.m_STTProvider = STTProvider.Whisper

	-- LLM settings
	self.m_LLMModel = "claude-3-haiku-20240307" -- Fast responses

	-- Active voice sessions per player
	---@type table<string, VoiceSession>
	self.m_Sessions = {}

	-- Pending TTS queue
	---@type TTSRequest[]
	self.m_TTSQueue = {}

	-- Pending STT results
	---@type STTResult[]
	self.m_STTResults = {}

	-- Bot voice assignments
	---@type table<string, string>
	self.m_BotVoices = {} -- [botName] = voiceId
end

---@class VoiceSession
---@field playerId string
---@field playerName string
---@field isListening boolean
---@field lastActivity number
---@field audioBuffer any
---@field conversationHistory table

---@class TTSRequest
---@field id string
---@field text string
---@field voiceId string
---@field playerId string Target player
---@field position Vec3|nil For proximity chat
---@field timestamp number
---@field status string pending, processing, completed, failed

---@class STTResult
---@field id string
---@field playerId string
---@field transcript string
---@field confidence number
---@field timestamp number

function VoiceBridge:RegisterEvents()
	Events:Subscribe('Extension:Loaded', self, self.OnExtensionLoaded)
	Events:Subscribe('Engine:Update', self, self.OnUpdate)

	-- Player voice events (from client-side VoIP capture)
	NetEvents:Subscribe('RMFunBots:VoiceData', self, self.OnVoiceData)
	NetEvents:Subscribe('RMFunBots:VoicePTT', self, self.OnVoicePTT) -- Push-to-talk

	-- MCP bridge responses
	NetEvents:Subscribe('RMFunBots:MCPResponse', self, self.OnMCPResponse)
end

function VoiceBridge:OnExtensionLoaded(p_Name)
	if p_Name == self._ExtensionName then
		self:Connect()
	end
end

-- =============================================
-- MCP Connection
-- =============================================

---Connect to MCP voice bridge server
function VoiceBridge:Connect()
	self.m_State = BridgeState.Connecting
	m_Logger:Write("Connecting to MCP voice bridge at " .. self.m_MCPEndpoint)

	-- In VU, we'd use HTTP requests to communicate with MCP server
	-- The MCP server handles TTS/STT/LLM and communicates back via NetEvents

	-- Send connection request
	self:SendMCPRequest("connect", {
		modId = "rm-funbots",
		capabilities = {
			"tts",
			"stt",
			"llm",
			"proximity_chat",
		}
	})
end

---Send request to MCP server
---@param p_Action string
---@param p_Data table
function VoiceBridge:SendMCPRequest(p_Action, p_Data)
	-- This would be implemented via HTTP POST to MCP server
	-- For now, using VU's HTTP library

	local s_Request = {
		action = p_Action,
		data = p_Data,
		timestamp = SharedUtils:GetTimeMS(),
	}

	-- VU HTTP request (placeholder - actual implementation depends on VU HTTP API)
	local s_Success, s_Error = pcall(function()
		-- Net:HTTP():PostAsync(self.m_MCPEndpoint, json.encode(s_Request))
		m_Logger:Write("MCP Request: " .. p_Action)
	end)

	if not s_Success then
		m_Logger:Warning("MCP request failed: " .. tostring(s_Error))
	end
end

---Handle MCP response
---@param p_Response table
function VoiceBridge:OnMCPResponse(p_Response)
	if p_Response.action == "connected" then
		self.m_State = BridgeState.Connected
		self.m_TTSVoices = p_Response.data.voices or {}
		m_Logger:Write("Connected to MCP voice bridge")

	elseif p_Response.action == "tts_complete" then
		self:OnTTSComplete(p_Response.data)

	elseif p_Response.action == "stt_result" then
		self:OnSTTResult(p_Response.data)

	elseif p_Response.action == "llm_response" then
		self:OnLLMResponse(p_Response.data)

	elseif p_Response.action == "error" then
		m_Logger:Warning("MCP error: " .. p_Response.data.message)
	end
end

-- =============================================
-- Text-to-Speech
-- =============================================

---Queue TTS for bot speech
---@param p_Bot Bot
---@param p_Text string
---@param p_TargetPlayer Player|nil Specific player, or nil for proximity
---@param p_Priority integer|nil
function VoiceBridge:QueueBotSpeech(p_Bot, p_Text, p_TargetPlayer, p_Priority)
	if self.m_State ~= BridgeState.Connected then
		m_Logger:Write("Cannot queue TTS - not connected")
		return
	end

	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_VoiceId = self:GetBotVoice(s_BotName)
	local s_Position = nil

	if p_Bot.m_Player.soldier then
		s_Position = p_Bot.m_Player.soldier.worldTransform.trans
	end

	local s_Request = {
		id = s_BotName .. "_" .. tostring(SharedUtils:GetTimeMS()),
		text = p_Text,
		voiceId = s_VoiceId,
		botName = s_BotName,
		playerId = p_TargetPlayer and p_TargetPlayer.name or nil,
		position = s_Position,
		timestamp = SharedUtils:GetTimeMS(),
		status = "pending",
		priority = p_Priority or 2,
	}

	-- Insert by priority
	local s_Inserted = false
	for i, l_Req in ipairs(self.m_TTSQueue) do
		if s_Request.priority > l_Req.priority then
			table.insert(self.m_TTSQueue, i, s_Request)
			s_Inserted = true
			break
		end
	end

	if not s_Inserted then
		table.insert(self.m_TTSQueue, s_Request)
	end

	m_Logger:Write("TTS queued: " .. p_Text:sub(1, 50) .. "...")
end

---Process TTS queue
function VoiceBridge:ProcessTTSQueue()
	if #self.m_TTSQueue == 0 then
		return
	end

	-- Find first pending request
	for _, l_Request in ipairs(self.m_TTSQueue) do
		if l_Request.status == "pending" then
			l_Request.status = "processing"

			self:SendMCPRequest("tts", {
				id = l_Request.id,
				text = l_Request.text,
				voiceId = l_Request.voiceId,
				provider = self.m_TTSProvider,
			})

			break -- Process one at a time
		end
	end
end

---Handle TTS completion
---@param p_Data table
function VoiceBridge:OnTTSComplete(p_Data)
	-- Find request
	for i, l_Request in ipairs(self.m_TTSQueue) do
		if l_Request.id == p_Data.id then
			if p_Data.success then
				l_Request.status = "completed"

				-- Send audio to target player(s)
				self:DeliverAudio(l_Request, p_Data.audioData)
			else
				l_Request.status = "failed"
				m_Logger:Warning("TTS failed: " .. (p_Data.error or "unknown"))
			end

			-- Remove from queue
			table.remove(self.m_TTSQueue, i)
			break
		end
	end
end

---Deliver audio to player(s)
---@param p_Request TTSRequest
---@param p_AudioData any
function VoiceBridge:DeliverAudio(p_Request, p_AudioData)
	if p_Request.playerId then
		-- Send to specific player
		local s_Player = PlayerManager:GetPlayerByName(p_Request.playerId)
		if s_Player then
			NetEvents:SendTo('RMFunBots:PlayAudio', s_Player, {
				audioData = p_AudioData,
				botName = p_Request.botName,
				position = p_Request.position,
			})
		end
	elseif p_Request.position then
		-- Proximity-based delivery
		local s_Players = PlayerManager:GetPlayers()
		for _, l_Player in ipairs(s_Players) do
			if l_Player and l_Player.soldier then
				local s_PlayerPos = l_Player.soldier.worldTransform.trans
				local s_Distance = s_PlayerPos:Distance(p_Request.position)

				if s_Distance <= m_Config.Voice.ProximityRange then
					-- Calculate volume based on distance
					local s_Volume = 1.0 - (s_Distance / m_Config.Voice.ProximityRange)

					NetEvents:SendTo('RMFunBots:PlayAudio', l_Player, {
						audioData = p_AudioData,
						botName = p_Request.botName,
						position = p_Request.position,
						volume = s_Volume,
					})
				end
			end
		end
	end
end

---Get or assign voice for bot
---@param p_BotName string
---@return string
function VoiceBridge:GetBotVoice(p_BotName)
	if self.m_BotVoices[p_BotName] then
		return self.m_BotVoices[p_BotName]
	end

	-- Assign a voice based on bot characteristics
	-- Could be based on kit, nationality, etc.
	local s_AvailableVoices = {}
	for l_VoiceId, _ in pairs(self.m_TTSVoices) do
		s_AvailableVoices[#s_AvailableVoices + 1] = l_VoiceId
	end

	if #s_AvailableVoices > 0 then
		-- Hash bot name to get consistent voice
		local s_Hash = 0
		for i = 1, #p_BotName do
			s_Hash = s_Hash + string.byte(p_BotName, i)
		end
		local s_VoiceIndex = (s_Hash % #s_AvailableVoices) + 1
		self.m_BotVoices[p_BotName] = s_AvailableVoices[s_VoiceIndex]
	else
		self.m_BotVoices[p_BotName] = "default"
	end

	return self.m_BotVoices[p_BotName]
end

-- =============================================
-- Speech-to-Text
-- =============================================

---Handle incoming voice data from player
---@param p_Player Player
---@param p_AudioData any
function VoiceBridge:OnVoiceData(p_Player, p_AudioData)
	if self.m_State ~= BridgeState.Connected then
		return
	end

	local s_Session = self.m_Sessions[p_Player.name]
	if not s_Session or not s_Session.isListening then
		return
	end

	-- Buffer audio data
	-- In real implementation, we'd accumulate audio chunks

	-- When buffer is complete, send for transcription
	self:SendMCPRequest("stt", {
		playerId = p_Player.name,
		audioData = p_AudioData,
		provider = self.m_STTProvider,
	})
end

---Handle push-to-talk events
---@param p_Player Player
---@param p_IsPressed boolean
function VoiceBridge:OnVoicePTT(p_Player, p_IsPressed)
	local s_Session = self:GetOrCreateSession(p_Player)

	s_Session.isListening = p_IsPressed
	s_Session.lastActivity = SharedUtils:GetTimeMS()

	if p_IsPressed then
		m_Logger:Write("PTT started: " .. p_Player.name)
	else
		m_Logger:Write("PTT ended: " .. p_Player.name)
	end
end

---Handle STT result
---@param p_Data table
function VoiceBridge:OnSTTResult(p_Data)
	local s_Result = {
		id = p_Data.id,
		playerId = p_Data.playerId,
		transcript = p_Data.transcript,
		confidence = p_Data.confidence or 1.0,
		timestamp = SharedUtils:GetTimeMS(),
	}

	table.insert(self.m_STTResults, s_Result)

	m_Logger:Write("STT result [" .. p_Data.playerId .. "]: " .. p_Data.transcript)

	-- Process the voice command
	self:ProcessVoiceCommand(p_Data.playerId, p_Data.transcript)
end

-- =============================================
-- LLM Command Processing
-- =============================================

---Process voice command through LLM
---@param p_PlayerId string
---@param p_Transcript string
function VoiceBridge:ProcessVoiceCommand(p_PlayerId, p_Transcript)
	local s_Player = PlayerManager:GetPlayerByName(p_PlayerId)
	if not s_Player then
		return
	end

	local s_Session = self.m_Sessions[p_PlayerId]
	if not s_Session then
		return
	end

	-- Build context for LLM
	local s_Context = self:BuildCommandContext(s_Player)

	-- Send to LLM for interpretation
	self:SendMCPRequest("llm", {
		playerId = p_PlayerId,
		transcript = p_Transcript,
		context = s_Context,
		conversationHistory = s_Session.conversationHistory,
		systemPrompt = self:GetCommandSystemPrompt(),
	})
end

---Build context for command interpretation
---@param p_Player Player
---@return table
function VoiceBridge:BuildCommandContext(p_Player)
	local s_Context = {
		playerName = p_Player.name,
		teamId = p_Player.teamId,
		squadId = p_Player.squadId,
		isSquadLeader = p_Player.isSquadLeader,
		position = nil,
		nearbyBots = {},
		currentObjective = nil,
	}

	if p_Player.soldier then
		s_Context.position = {
			x = p_Player.soldier.worldTransform.trans.x,
			y = p_Player.soldier.worldTransform.trans.y,
			z = p_Player.soldier.worldTransform.trans.z,
		}
	end

	-- Get nearby bot info
	local s_BotsInSquad = g_RMFunBotsUtilities and
		g_RMFunBotsUtilities:GetBotsInSquad(p_Player.teamId, p_Player.squadId) or {}

	for _, l_Bot in ipairs(s_BotsInSquad) do
		if l_Bot.m_Player then
			table.insert(s_Context.nearbyBots, {
				name = l_Bot.m_Player.name,
				kit = l_Bot.m_Kit or "unknown",
				status = l_Bot.m_ActiveStateIndex and "active" or "idle",
			})
		end
	end

	return s_Context
end

---Get system prompt for command interpretation
---@return string
function VoiceBridge:GetCommandSystemPrompt()
	return [[
You are interpreting voice commands for a military simulation game (Reality Mod for BF3).
The player is a squad leader giving orders to AI squad members.

Available commands:
- MOVE: Move squad or specific bot to location (e.g., "move to that building", "Alpha, move up")
- HOLD: Hold current position
- ATTACK: Attack specified target/location
- DEFEND: Defend specified location
- FOLLOW: Follow the squad leader
- COVER: Provide covering fire
- SUPPRESS: Suppress target area
- FLANK: Flank left or right
- FALL_BACK: Fall back to previous position
- HALT: Stop all movement
- SPREAD_OUT: Increase spacing
- TIGHTEN_UP: Decrease spacing
- STATUS: Report status

Respond with JSON containing:
{
  "command": "COMMAND_NAME",
  "target": "specific bot name or 'all'",
  "parameters": { additional params },
  "confidence": 0.0-1.0,
  "response": "Acknowledgement phrase for bot to say"
}

If the input is unclear, ask for clarification with:
{
  "command": "CLARIFY",
  "question": "What to ask"
}
]]
end

---Handle LLM response
---@param p_Data table
function VoiceBridge:OnLLMResponse(p_Data)
	local s_PlayerId = p_Data.playerId
	local s_Response = p_Data.response

	if not s_Response then
		return
	end

	-- Parse LLM response
	local s_Success, s_Command = pcall(function()
		return json.decode(s_Response)
	end)

	if not s_Success or not s_Command then
		m_Logger:Warning("Failed to parse LLM response")
		return
	end

	-- Update conversation history
	local s_Session = self.m_Sessions[s_PlayerId]
	if s_Session then
		table.insert(s_Session.conversationHistory, {
			role = "user",
			content = p_Data.transcript,
		})
		table.insert(s_Session.conversationHistory, {
			role = "assistant",
			content = s_Response,
		})

		-- Limit history size
		while #s_Session.conversationHistory > 20 do
			table.remove(s_Session.conversationHistory, 1)
		end
	end

	-- Execute command
	if s_Command.command == "CLARIFY" then
		-- Bot asks for clarification
		self:BotAskClarification(s_PlayerId, s_Command.question)
	else
		self:ExecuteVoiceCommand(s_PlayerId, s_Command)
	end
end

---Execute parsed voice command
---@param p_PlayerId string
---@param p_Command table
function VoiceBridge:ExecuteVoiceCommand(p_PlayerId, p_Command)
	local s_Player = PlayerManager:GetPlayerByName(p_PlayerId)
	if not s_Player then
		return
	end

	m_Logger:Write("Executing voice command: " .. p_Command.command ..
		" (confidence: " .. tostring(p_Command.confidence) .. ")")

	-- Dispatch command to CommandHandler
	Events:Dispatch('RMFunBots:VoiceCommand', s_Player, p_Command.command, {
		target = p_Command.target,
		parameters = p_Command.parameters,
	})

	-- Have bot acknowledge
	if p_Command.response and p_Command.target and p_Command.target ~= "all" then
		local s_Bots = g_RMFunBotsUtilities and
			g_RMFunBotsUtilities:GetBotsInSquad(s_Player.teamId, s_Player.squadId) or {}

		for _, l_Bot in ipairs(s_Bots) do
			if l_Bot.m_Player and l_Bot.m_Player.name == p_Command.target then
				self:QueueBotSpeech(l_Bot, p_Command.response, s_Player)
				break
			end
		end
	elseif p_Command.response then
		-- Squad leader bot acknowledges
		local s_Bots = g_RMFunBotsUtilities and
			g_RMFunBotsUtilities:GetBotsInSquad(s_Player.teamId, s_Player.squadId) or {}

		if #s_Bots > 0 then
			self:QueueBotSpeech(s_Bots[1], p_Command.response, s_Player)
		end
	end
end

---Have bot ask for clarification
---@param p_PlayerId string
---@param p_Question string
function VoiceBridge:BotAskClarification(p_PlayerId, p_Question)
	local s_Player = PlayerManager:GetPlayerByName(p_PlayerId)
	if not s_Player then
		return
	end

	local s_Bots = g_RMFunBotsUtilities and
		g_RMFunBotsUtilities:GetBotsInSquad(s_Player.teamId, s_Player.squadId) or {}

	if #s_Bots > 0 then
		self:QueueBotSpeech(s_Bots[1], p_Question, s_Player)
	end
end

-- =============================================
-- Session Management
-- =============================================

---Get or create voice session for player
---@param p_Player Player
---@return VoiceSession
function VoiceBridge:GetOrCreateSession(p_Player)
	if not self.m_Sessions[p_Player.name] then
		self.m_Sessions[p_Player.name] = {
			playerId = p_Player.id,
			playerName = p_Player.name,
			isListening = false,
			lastActivity = SharedUtils:GetTimeMS(),
			audioBuffer = nil,
			conversationHistory = {},
		}
	end
	return self.m_Sessions[p_Player.name]
end

-- =============================================
-- Update Loop
-- =============================================

---Main update
---@param p_DeltaTime number
function VoiceBridge:OnUpdate(p_DeltaTime)
	-- Process TTS queue
	if self.m_State == BridgeState.Connected then
		self:ProcessTTSQueue()
	end

	-- Clean up old sessions
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_SessionTimeout = 300000 -- 5 minutes

	for l_Name, l_Session in pairs(self.m_Sessions) do
		if (s_CurrentTime - l_Session.lastActivity) > s_SessionTimeout then
			self.m_Sessions[l_Name] = nil
		end
	end

	-- Clean up old STT results
	local s_ResultTimeout = 60000 -- 1 minute
	local s_NewResults = {}
	for _, l_Result in ipairs(self.m_STTResults) do
		if (s_CurrentTime - l_Result.timestamp) < s_ResultTimeout then
			table.insert(s_NewResults, l_Result)
		end
	end
	self.m_STTResults = s_NewResults
end

-- Singleton
if g_VoiceBridge == nil then
	---@type VoiceBridge
	g_VoiceBridge = VoiceBridge()
end

return g_VoiceBridge
