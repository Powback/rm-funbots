---@class RadioComms
---@overload fun():RadioComms
RadioComms = class('RadioComms')

---@type Logger
local m_Logger = Logger("RadioComms", true)

-- Communication types
local CommType = {
	-- Contact reports
	ContactReport = "contact_report",     -- Enemy spotted
	LostContact = "lost_contact",         -- Lost sight of enemy
	TargetDown = "target_down",           -- Killed enemy

	-- Status reports
	StatusReport = "status_report",       -- General status
	CasualtyReport = "casualty_report",   -- Team member down
	AmmoLow = "ammo_low",                 -- Low on ammunition
	NeedMedic = "need_medic",             -- Medical assistance needed
	NeedSupport = "need_support",         -- Fire support needed

	-- Orders/Requests
	MoveOrder = "move_order",             -- Order to move
	HoldOrder = "hold_order",             -- Order to hold position
	AttackOrder = "attack_order",         -- Order to attack
	FallbackOrder = "fallback_order",     -- Order to fall back
	SupportRequest = "support_request",   -- Request for support

	-- Acknowledgements
	Acknowledge = "acknowledge",          -- Roger/Copy
	Negative = "negative",                -- Negative/Cannot comply
	Wilco = "wilco",                      -- Will comply

	-- Tactical callouts
	Moving = "moving",                    -- Moving to position
	InPosition = "in_position",           -- Reached position
	Suppressing = "suppressing",          -- Providing suppressive fire
	Covering = "covering",                -- Providing cover
	Reloading = "reloading",              -- Reloading weapon
	Grenade = "grenade",                  -- Grenade thrown/incoming
	Flashbang = "flashbang",              -- Flashbang thrown
}

-- Priority levels
local Priority = {
	Low = 1,
	Normal = 2,
	High = 3,
	Critical = 4,
}

-- Radio phrases (can be used for TTS in Phase 3)
local RadioPhrases = {
	[CommType.ContactReport] = {
		"Contact, {direction}, {distance} meters",
		"Enemy spotted, {direction}",
		"Hostile {direction}, {distance} out",
		"Visual on enemy, {direction}",
	},
	[CommType.LostContact] = {
		"Lost visual",
		"Target lost",
		"No visual on hostile",
	},
	[CommType.TargetDown] = {
		"Target down",
		"Hostile eliminated",
		"Tango down",
		"Got him",
	},
	[CommType.CasualtyReport] = {
		"Man down!",
		"{name} is down!",
		"We've got a casualty",
		"Need a medic here",
	},
	[CommType.AmmoLow] = {
		"Running low on ammo",
		"Need ammunition",
		"Magazine count low",
	},
	[CommType.Moving] = {
		"Moving",
		"On the move",
		"Repositioning",
	},
	[CommType.InPosition] = {
		"In position",
		"Set",
		"Ready",
		"At objective",
	},
	[CommType.Suppressing] = {
		"Suppressing",
		"Laying down fire",
		"Covering fire",
	},
	[CommType.Covering] = {
		"I've got you covered",
		"Covering",
		"Providing cover",
	},
	[CommType.Reloading] = {
		"Reloading!",
		"Changing mag",
		"Cover me, reloading",
	},
	[CommType.Grenade] = {
		"Frag out!",
		"Grenade!",
		"Incoming!",
	},
	[CommType.Acknowledge] = {
		"Copy",
		"Roger",
		"Understood",
		"Affirm",
	},
	[CommType.Negative] = {
		"Negative",
		"Cannot comply",
		"No can do",
	},
	[CommType.Wilco] = {
		"Wilco",
		"Roger, moving",
		"On it",
	},
}

-- Configuration
local COMMS_CONFIG = {
	MessageCooldown = 2.0,           -- Seconds between similar messages
	MaxQueueSize = 10,               -- Max queued messages per squad
	BroadcastRange = 500,            -- Range for radio broadcasts (meters)
	ProximityRange = 30,             -- Range for direct voice (meters)
	MessageLifetime = 30,            -- Seconds before message expires
}

function RadioComms:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("RadioComms initialized")
end

function RadioComms:RegisterVars()
	-- Message queues per squad
	---@type table<string, CommMessage[]>
	self.m_MessageQueues = {}

	-- Recent messages for cooldown
	---@type table<string, number>
	self.m_RecentMessages = {} -- [squadKey_commType] = timestamp

	-- Subscribers (other systems listening to comms)
	---@type table<string, function[]>
	self.m_Subscribers = {}

	-- Message history for context
	---@type CommMessage[]
	self.m_MessageHistory = {}
	self.m_MaxHistorySize = 100
end

---@class CommMessage
---@field id string
---@field senderId string Bot player name
---@field senderTeam integer
---@field senderSquad integer
---@field type string Comm type
---@field priority integer
---@field data table Additional data
---@field phrase string|nil Selected phrase
---@field timestamp number
---@field recipients string[] "squad", "team", "proximity", or specific player names

function RadioComms:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('Player:Killed', self, self.OnPlayerKilled)
end

-- =============================================
-- Message Sending
-- =============================================

---Send a radio message
---@param p_Sender Bot|Player
---@param p_Type string CommType
---@param p_Data table|nil Additional data
---@param p_Recipients string[]|nil Default is squad
---@param p_Priority integer|nil Default is Normal
function RadioComms:SendMessage(p_Sender, p_Type, p_Data, p_Recipients, p_Priority)
	local s_SenderPlayer = nil
	if type(p_Sender.m_Player) ~= "nil" then
		s_SenderPlayer = p_Sender.m_Player -- Bot
	else
		s_SenderPlayer = p_Sender -- Player
	end

	if not s_SenderPlayer then
		return
	end

	local s_TeamId = s_SenderPlayer.teamId
	local s_SquadId = s_SenderPlayer.squadId or 0
	local s_Key = self:GetSquadKey(s_TeamId, s_SquadId)

	-- Check cooldown
	local s_CooldownKey = s_Key .. "_" .. p_Type
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_LastTime = self.m_RecentMessages[s_CooldownKey] or 0

	if (s_CurrentTime - s_LastTime) / 1000 < COMMS_CONFIG.MessageCooldown then
		return -- On cooldown
	end

	-- Create message
	local s_Message = {
		id = s_SenderPlayer.name .. "_" .. tostring(s_CurrentTime),
		senderId = s_SenderPlayer.name,
		senderTeam = s_TeamId,
		senderSquad = s_SquadId,
		type = p_Type,
		priority = p_Priority or Priority.Normal,
		data = p_Data or {},
		phrase = self:SelectPhrase(p_Type, p_Data),
		timestamp = s_CurrentTime,
		recipients = p_Recipients or { "squad" },
	}

	-- Add position data if available
	if s_SenderPlayer.soldier then
		s_Message.data.senderPosition = s_SenderPlayer.soldier.worldTransform.trans
	end

	-- Queue message
	self:QueueMessage(s_Key, s_Message)

	-- Update cooldown
	self.m_RecentMessages[s_CooldownKey] = s_CurrentTime

	-- Notify subscribers
	self:NotifySubscribers(s_Message)

	-- Add to history
	self:AddToHistory(s_Message)

	m_Logger:Write("[" .. s_SenderPlayer.name .. "] " .. (s_Message.phrase or p_Type))
end

---Select an appropriate phrase for the message
---@param p_Type string
---@param p_Data table|nil
---@return string|nil
function RadioComms:SelectPhrase(p_Type, p_Data)
	local s_Phrases = RadioPhrases[p_Type]
	if not s_Phrases or #s_Phrases == 0 then
		return nil
	end

	-- Select random phrase
	local s_Phrase = s_Phrases[math.random(1, #s_Phrases)]

	-- Replace placeholders
	if p_Data then
		for l_Key, l_Value in pairs(p_Data) do
			s_Phrase = string.gsub(s_Phrase, "{" .. l_Key .. "}", tostring(l_Value))
		end
	end

	return s_Phrase
end

---Queue a message
---@param p_SquadKey string
---@param p_Message CommMessage
function RadioComms:QueueMessage(p_SquadKey, p_Message)
	if not self.m_MessageQueues[p_SquadKey] then
		self.m_MessageQueues[p_SquadKey] = {}
	end

	local s_Queue = self.m_MessageQueues[p_SquadKey]

	-- Sort by priority (higher priority first)
	local s_Inserted = false
	for i, l_Msg in ipairs(s_Queue) do
		if p_Message.priority > l_Msg.priority then
			table.insert(s_Queue, i, p_Message)
			s_Inserted = true
			break
		end
	end

	if not s_Inserted then
		table.insert(s_Queue, p_Message)
	end

	-- Trim queue if too large
	while #s_Queue > COMMS_CONFIG.MaxQueueSize do
		table.remove(s_Queue)
	end
end

-- =============================================
-- Convenience Methods
-- =============================================

---Report enemy contact
---@param p_Bot Bot
---@param p_EnemyPosition Vec3
---@param p_EnemyCount integer|nil
function RadioComms:ReportContact(p_Bot, p_EnemyPosition, p_EnemyCount)
	if not p_Bot or not p_Bot.m_Player or not p_Bot.m_Player.soldier then
		return
	end

	local s_BotPos = p_Bot.m_Player.soldier.worldTransform.trans
	local s_Direction = self:GetCardinalDirection(s_BotPos, p_EnemyPosition)
	local s_Distance = math.floor(s_BotPos:Distance(p_EnemyPosition))

	self:SendMessage(p_Bot, CommType.ContactReport, {
		direction = s_Direction,
		distance = s_Distance,
		enemyPosition = p_EnemyPosition,
		enemyCount = p_EnemyCount or 1,
	}, { "squad", "team" }, Priority.High)
end

---Report casualty
---@param p_Bot Bot
---@param p_CasualtyName string
function RadioComms:ReportCasualty(p_Bot, p_CasualtyName)
	self:SendMessage(p_Bot, CommType.CasualtyReport, {
		name = p_CasualtyName,
	}, { "squad" }, Priority.High)
end

---Report moving
---@param p_Bot Bot
---@param p_Destination Vec3|nil
function RadioComms:ReportMoving(p_Bot, p_Destination)
	self:SendMessage(p_Bot, CommType.Moving, {
		destination = p_Destination,
	}, { "squad" }, Priority.Low)
end

---Report in position
---@param p_Bot Bot
function RadioComms:ReportInPosition(p_Bot)
	self:SendMessage(p_Bot, CommType.InPosition, {}, { "squad" }, Priority.Normal)
end

---Report suppressing
---@param p_Bot Bot
---@param p_TargetArea Vec3
function RadioComms:ReportSuppressing(p_Bot, p_TargetArea)
	self:SendMessage(p_Bot, CommType.Suppressing, {
		targetArea = p_TargetArea,
	}, { "squad" }, Priority.Normal)
end

---Acknowledge order
---@param p_Bot Bot
function RadioComms:Acknowledge(p_Bot)
	self:SendMessage(p_Bot, CommType.Acknowledge, {}, { "squad" }, Priority.Low)
end

---Report negative
---@param p_Bot Bot
---@param p_Reason string|nil
function RadioComms:Negative(p_Bot, p_Reason)
	self:SendMessage(p_Bot, CommType.Negative, {
		reason = p_Reason,
	}, { "squad" }, Priority.Normal)
end

---Report reloading
---@param p_Bot Bot
function RadioComms:ReportReloading(p_Bot)
	self:SendMessage(p_Bot, CommType.Reloading, {}, { "proximity" }, Priority.Normal)
end

---Report grenade
---@param p_Bot Bot
---@param p_Position Vec3
---@param p_IsIncoming boolean
function RadioComms:ReportGrenade(p_Bot, p_Position, p_IsIncoming)
	self:SendMessage(p_Bot, CommType.Grenade, {
		position = p_Position,
		incoming = p_IsIncoming,
	}, { "proximity" }, Priority.Critical)
end

-- =============================================
-- Message Retrieval
-- =============================================

---Get pending messages for a bot
---@param p_Bot Bot
---@return CommMessage[]
function RadioComms:GetMessagesForBot(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return {}
	end

	local s_TeamId = p_Bot.m_Player.teamId
	local s_SquadId = p_Bot.m_Player.squadId or 0
	local s_BotName = p_Bot.m_Player.name
	local s_BotPos = nil

	if p_Bot.m_Player.soldier then
		s_BotPos = p_Bot.m_Player.soldier.worldTransform.trans
	end

	local s_Messages = {}
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Check all queues
	for l_Key, l_Queue in pairs(self.m_MessageQueues) do
		for _, l_Message in ipairs(l_Queue) do
			-- Check if message is for this bot
			local s_IsRecipient = false

			for _, l_Recipient in ipairs(l_Message.recipients) do
				if l_Recipient == s_BotName then
					s_IsRecipient = true
					break
				elseif l_Recipient == "squad" and
					l_Message.senderTeam == s_TeamId and
					l_Message.senderSquad == s_SquadId then
					s_IsRecipient = true
					break
				elseif l_Recipient == "team" and l_Message.senderTeam == s_TeamId then
					s_IsRecipient = true
					break
				elseif l_Recipient == "proximity" and s_BotPos and l_Message.data.senderPosition then
					local s_Distance = s_BotPos:Distance(l_Message.data.senderPosition)
					if s_Distance <= COMMS_CONFIG.ProximityRange then
						s_IsRecipient = true
						break
					end
				end
			end

			-- Check message age
			local s_Age = (s_CurrentTime - l_Message.timestamp) / 1000
			if s_IsRecipient and s_Age < COMMS_CONFIG.MessageLifetime then
				s_Messages[#s_Messages + 1] = l_Message
			end
		end
	end

	return s_Messages
end

---Get recent contact reports for team
---@param p_TeamId integer
---@param p_MaxAge number|nil Max age in seconds
---@return CommMessage[]
function RadioComms:GetRecentContacts(p_TeamId, p_MaxAge)
	local s_MaxAge = p_MaxAge or 30
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_Contacts = {}

	for _, l_Message in ipairs(self.m_MessageHistory) do
		if l_Message.type == CommType.ContactReport and
			l_Message.senderTeam == p_TeamId then
			local s_Age = (s_CurrentTime - l_Message.timestamp) / 1000
			if s_Age < s_MaxAge then
				s_Contacts[#s_Contacts + 1] = l_Message
			end
		end
	end

	return s_Contacts
end

-- =============================================
-- Subscription System
-- =============================================

---Subscribe to a message type
---@param p_Type string CommType
---@param p_Callback function
function RadioComms:Subscribe(p_Type, p_Callback)
	if not self.m_Subscribers[p_Type] then
		self.m_Subscribers[p_Type] = {}
	end
	table.insert(self.m_Subscribers[p_Type], p_Callback)
end

---Notify subscribers of a message
---@param p_Message CommMessage
function RadioComms:NotifySubscribers(p_Message)
	local s_Callbacks = self.m_Subscribers[p_Message.type]
	if s_Callbacks then
		for _, l_Callback in ipairs(s_Callbacks) do
			local s_Success, s_Error = pcall(l_Callback, p_Message)
			if not s_Success then
				m_Logger:Warning("Subscriber error: " .. tostring(s_Error))
			end
		end
	end

	-- Also notify "all" subscribers
	local s_AllCallbacks = self.m_Subscribers["all"]
	if s_AllCallbacks then
		for _, l_Callback in ipairs(s_AllCallbacks) do
			local s_Success, s_Error = pcall(l_Callback, p_Message)
			if not s_Success then
				m_Logger:Warning("Subscriber error: " .. tostring(s_Error))
			end
		end
	end
end

-- =============================================
-- Update & Cleanup
-- =============================================

---Main update
---@param p_DeltaTime number
function RadioComms:OnUpdate(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Clean up old messages from queues
	for l_Key, l_Queue in pairs(self.m_MessageQueues) do
		local s_NewQueue = {}
		for _, l_Message in ipairs(l_Queue) do
			local s_Age = (s_CurrentTime - l_Message.timestamp) / 1000
			if s_Age < COMMS_CONFIG.MessageLifetime then
				s_NewQueue[#s_NewQueue + 1] = l_Message
			end
		end
		self.m_MessageQueues[l_Key] = s_NewQueue
	end

	-- Clean up old cooldowns
	for l_Key, l_Time in pairs(self.m_RecentMessages) do
		if (s_CurrentTime - l_Time) / 1000 > COMMS_CONFIG.MessageCooldown * 10 then
			self.m_RecentMessages[l_Key] = nil
		end
	end
end

---Add to history
---@param p_Message CommMessage
function RadioComms:AddToHistory(p_Message)
	table.insert(self.m_MessageHistory, 1, p_Message)

	while #self.m_MessageHistory > self.m_MaxHistorySize do
		table.remove(self.m_MessageHistory)
	end
end

---Handle player killed
---@param p_Player Player
function RadioComms:OnPlayerKilled(p_Player)
	-- Could trigger casualty reports from nearby bots
end

-- =============================================
-- Utility Functions
-- =============================================

---Get cardinal direction
---@param p_From Vec3
---@param p_To Vec3
---@return string
function RadioComms:GetCardinalDirection(p_From, p_To)
	local s_Dir = Vec3(p_To.x - p_From.x, 0, p_To.z - p_From.z)
	local s_Angle = math.atan2(s_Dir.x, s_Dir.z) * (180 / math.pi)

	-- Normalize to 0-360
	if s_Angle < 0 then
		s_Angle = s_Angle + 360
	end

	-- Convert to cardinal
	if s_Angle >= 337.5 or s_Angle < 22.5 then return "north"
	elseif s_Angle >= 22.5 and s_Angle < 67.5 then return "northeast"
	elseif s_Angle >= 67.5 and s_Angle < 112.5 then return "east"
	elseif s_Angle >= 112.5 and s_Angle < 157.5 then return "southeast"
	elseif s_Angle >= 157.5 and s_Angle < 202.5 then return "south"
	elseif s_Angle >= 202.5 and s_Angle < 247.5 then return "southwest"
	elseif s_Angle >= 247.5 and s_Angle < 292.5 then return "west"
	else return "northwest"
	end
end

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function RadioComms:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

-- Expose types for other modules
RadioComms.CommType = CommType
RadioComms.Priority = Priority

-- Singleton
if g_RadioComms == nil then
	---@type RadioComms
	g_RadioComms = RadioComms()
end

return g_RadioComms
