---@class VoiceCapture
---@overload fun():VoiceCapture
VoiceCapture = class('VoiceCapture')

---@type Logger
local m_Logger = Logger("VoiceCapture", true)

-- Voice capture states
local CaptureState = {
	Idle = "idle",
	Recording = "recording",
	Processing = "processing",
}

-- PTT key binding (default)
local DEFAULT_PTT_KEY = InputDeviceKeys.IDK_V

function VoiceCapture:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("VoiceCapture initialized")
end

function VoiceCapture:RegisterVars()
	-- State
	self.m_State = CaptureState.Idle
	self.m_IsEnabled = true

	-- Key bindings
	self.m_PTTKey = DEFAULT_PTT_KEY
	self.m_IsPTTPressed = false

	-- Audio buffer
	self.m_AudioBuffer = {}
	self.m_RecordStartTime = 0
	self.m_MaxRecordTime = 10.0 -- 10 seconds max

	-- Settings
	self.m_SampleRate = 16000 -- Whisper prefers 16kHz
	self.m_ChannelCount = 1 -- Mono

	-- UI
	self.m_ShowRecordingIndicator = true
end

function VoiceCapture:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('Player:UpdateInput', self, self.OnUpdateInput)

	-- Server events for audio playback
	NetEvents:Subscribe('RMFunBots:PlayAudio', self, self.OnPlayAudio)

	-- Console commands
	Console:Register('rmfb_voice_enable', 'Enable/disable voice capture', function(args)
		self.m_IsEnabled = args[1] ~= "0"
		m_Logger:Write("Voice capture " .. (self.m_IsEnabled and "enabled" or "disabled"))
	end)

	Console:Register('rmfb_voice_ptt', 'Set PTT key (key code)', function(args)
		if args[1] then
			self.m_PTTKey = tonumber(args[1]) or DEFAULT_PTT_KEY
			m_Logger:Write("PTT key set to: " .. tostring(self.m_PTTKey))
		end
	end)
end

-- =============================================
-- Input Handling
-- =============================================

---Handle input updates
---@param p_DeltaTime number
function VoiceCapture:OnUpdateInput(p_DeltaTime)
	if not self.m_IsEnabled then
		return
	end

	local s_WasPTTPressed = self.m_IsPTTPressed
	self.m_IsPTTPressed = InputManager:IsKeyDown(self.m_PTTKey)

	-- PTT state changed
	if self.m_IsPTTPressed ~= s_WasPTTPressed then
		if self.m_IsPTTPressed then
			self:StartRecording()
		else
			self:StopRecording()
		end
	end
end

-- =============================================
-- Recording
-- =============================================

---Start voice recording
function VoiceCapture:StartRecording()
	if self.m_State ~= CaptureState.Idle then
		return
	end

	m_Logger:Write("Starting voice recording")
	self.m_State = CaptureState.Recording
	self.m_RecordStartTime = SharedUtils:GetTimeMS()
	self.m_AudioBuffer = {}

	-- Notify server of PTT start
	NetEvents:Send('RMFunBots:VoicePTT', true)

	-- In VU, we'd need to hook into the VoIP system or use a custom audio capture
	-- This is a placeholder - actual implementation depends on VU audio API

	-- Show recording indicator
	if self.m_ShowRecordingIndicator then
		WebUI:ExecuteJS(string.format(
			'showRecordingIndicator(true)'
		))
	end
end

---Stop voice recording
function VoiceCapture:StopRecording()
	if self.m_State ~= CaptureState.Recording then
		return
	end

	m_Logger:Write("Stopping voice recording")
	self.m_State = CaptureState.Processing

	-- Notify server of PTT end
	NetEvents:Send('RMFunBots:VoicePTT', false)

	-- Send captured audio
	self:SendAudioData()

	-- Hide recording indicator
	if self.m_ShowRecordingIndicator then
		WebUI:ExecuteJS(string.format(
			'showRecordingIndicator(false)'
		))
	end

	self.m_State = CaptureState.Idle
end

---Send audio data to server
function VoiceCapture:SendAudioData()
	if #self.m_AudioBuffer == 0 then
		m_Logger:Write("No audio data to send")
		return
	end

	-- Convert buffer to base64 or binary format
	-- In VU, NetEvents can handle binary data

	NetEvents:Send('RMFunBots:VoiceData', {
		audioData = self.m_AudioBuffer,
		sampleRate = self.m_SampleRate,
		channels = self.m_ChannelCount,
		duration = (SharedUtils:GetTimeMS() - self.m_RecordStartTime) / 1000,
	})

	m_Logger:Write("Sent audio data (" .. #self.m_AudioBuffer .. " samples)")
end

-- =============================================
-- Audio Playback
-- =============================================

---Handle incoming audio from bots
---@param p_Data table
function VoiceCapture:OnPlayAudio(p_Data)
	local s_AudioData = p_Data.audioData
	local s_BotName = p_Data.botName
	local s_Position = p_Data.position
	local s_Volume = p_Data.volume or 1.0

	if not s_AudioData then
		return
	end

	m_Logger:Write("Playing audio from: " .. (s_BotName or "unknown"))

	-- In VU, we'd use the audio system to play the received audio
	-- This could use WebUI with Web Audio API or native VU audio

	-- Calculate spatial audio if position provided
	local s_ListenerPos = nil
	local s_LocalPlayer = PlayerManager:GetLocalPlayer()

	if s_LocalPlayer and s_LocalPlayer.soldier then
		s_ListenerPos = s_LocalPlayer.soldier.worldTransform.trans
	end

	if s_Position and s_ListenerPos then
		-- Calculate attenuation based on distance
		local s_Distance = s_ListenerPos:Distance(s_Position)
		local s_MaxDistance = 50 -- 50 meters

		if s_Distance > s_MaxDistance then
			return -- Too far to hear
		end

		s_Volume = s_Volume * (1 - (s_Distance / s_MaxDistance))

		-- Calculate panning based on direction
		local s_LocalRight = s_LocalPlayer.soldier.worldTransform.right
		local s_ToBot = Vec3(
			s_Position.x - s_ListenerPos.x,
			0,
			s_Position.z - s_ListenerPos.z
		)
		local s_Dot = s_LocalRight.x * s_ToBot.x + s_LocalRight.z * s_ToBot.z
		local s_Pan = math.max(-1, math.min(1, s_Dot / s_Distance))

		-- Pass to WebUI for playback
		WebUI:ExecuteJS(string.format(
			'playBotAudio("%s", %f, %f, "%s")',
			s_AudioData,
			s_Volume,
			s_Pan,
			s_BotName or ""
		))
	else
		-- Non-spatial playback
		WebUI:ExecuteJS(string.format(
			'playBotAudio("%s", %f, 0, "%s")',
			s_AudioData,
			s_Volume,
			s_BotName or ""
		))
	end
end

-- =============================================
-- Update Loop
-- =============================================

---Main update
---@param p_DeltaTime number
function VoiceCapture:OnUpdate(p_DeltaTime)
	-- Check for recording timeout
	if self.m_State == CaptureState.Recording then
		local s_RecordTime = (SharedUtils:GetTimeMS() - self.m_RecordStartTime) / 1000

		if s_RecordTime >= self.m_MaxRecordTime then
			m_Logger:Write("Recording timeout")
			self:StopRecording()
		end

		-- In a real implementation, we'd capture audio frames here
		-- and add them to m_AudioBuffer
	end
end

-- =============================================
-- Configuration
-- =============================================

---Enable or disable voice capture
---@param p_Enabled boolean
function VoiceCapture:SetEnabled(p_Enabled)
	self.m_IsEnabled = p_Enabled

	if not p_Enabled and self.m_State == CaptureState.Recording then
		self:StopRecording()
	end
end

---Set PTT key
---@param p_Key InputDeviceKeys
function VoiceCapture:SetPTTKey(p_Key)
	self.m_PTTKey = p_Key
end

---Get current state
---@return string
function VoiceCapture:GetState()
	return self.m_State
end

-- Singleton
if g_VoiceCapture == nil then
	---@type VoiceCapture
	g_VoiceCapture = VoiceCapture()
end

return g_VoiceCapture
