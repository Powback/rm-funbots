---@class SuppressionManager
---@overload fun():SuppressionManager
SuppressionManager = class('SuppressionManager')

---@type Logger
local m_Logger = Logger("SuppressionManager", true)

-- Suppression states
local SuppressionState = {
	None = "none",
	Suppressing = "suppressing",
	BeingSuppressed = "being_suppressed",
	Recovering = "recovering"
}

-- Suppression configuration
local SUPPRESSION_CONFIG = {
	-- How much suppression a bullet adds based on distance
	SuppressionPerBullet = 15,
	MaxSuppressionDistance = 50,      -- Max distance bullets add suppression
	SuppressionDecayRate = 5,         -- Points lost per second
	MaxSuppressionLevel = 100,

	-- Thresholds
	LightSuppressionThreshold = 25,   -- Start ducking
	MediumSuppressionThreshold = 50,  -- Reduced accuracy, slower movement
	HeavySuppressionThreshold = 75,   -- Pinned down, can't move

	-- Effects
	AccuracyPenaltyLight = 0.1,       -- 10% accuracy reduction
	AccuracyPenaltyMedium = 0.3,      -- 30% accuracy reduction
	AccuracyPenaltyHeavy = 0.6,       -- 60% accuracy reduction

	SpeedPenaltyMedium = 0.3,         -- 30% speed reduction
	SpeedPenaltyHeavy = 0.7,          -- 70% speed reduction (crawling)

	-- Suppressive fire settings
	SuppressiveFireDuration = 5.0,    -- Seconds to maintain suppressive fire
	SuppressiveFireBurstInterval = 0.3, -- Time between bursts
	SuppressiveFireSpread = 3.0,      -- Meters of random spread
}

function SuppressionManager:__init()
	self:RegisterVars()
	self:RegisterEvents()
end

function SuppressionManager:RegisterVars()
	-- Track suppression levels per bot
	---@type table<string, SuppressionData>
	self.m_SuppressionData = {}

	-- Track active suppressive fire tasks
	---@type table<string, SuppressiveFireTask>
	self.m_SuppressiveFire = {}

	-- Track known enemy positions for suppression
	---@type table<integer, Vec3[]>
	self.m_KnownEnemyPositions = {} -- [teamId] = array of positions
end

---@class SuppressionData
---@field level number Current suppression level (0-100)
---@field state string Current suppression state
---@field lastHitTime number Last time suppressed
---@field sourceDirection Vec3|nil Direction suppression is coming from
---@field inCover boolean Whether bot found cover

---@class SuppressiveFireTask
---@field targetPosition Vec3
---@field startTime number
---@field duration number
---@field lastBurstTime number
---@field spread number

function SuppressionManager:RegisterEvents()
	-- Listen for bullets passing near bots
	Events:Subscribe('Bullet:EntityCollision', self, self.OnBulletCollision)

	-- Listen for bot updates
	Events:Subscribe('RMFunBots:BotUpdate', self, self.OnBotUpdate)
end

-- =============================================
-- Suppression Tracking
-- =============================================

---Get or create suppression data for a bot
---@param p_BotName string
---@return SuppressionData
function SuppressionManager:GetSuppressionData(p_BotName)
	if not self.m_SuppressionData[p_BotName] then
		self.m_SuppressionData[p_BotName] = {
			level = 0,
			state = SuppressionState.None,
			lastHitTime = 0,
			sourceDirection = nil,
			inCover = false
		}
	end
	return self.m_SuppressionData[p_BotName]
end

---Add suppression to a bot
---@param p_BotName string
---@param p_Amount number
---@param p_SourceDirection Vec3|nil
function SuppressionManager:AddSuppression(p_BotName, p_Amount, p_SourceDirection)
	local s_Data = self:GetSuppressionData(p_BotName)

	s_Data.level = math.min(s_Data.level + p_Amount, SUPPRESSION_CONFIG.MaxSuppressionLevel)
	s_Data.lastHitTime = SharedUtils:GetTimeMS()
	s_Data.sourceDirection = p_SourceDirection

	-- Update state
	if s_Data.level >= SUPPRESSION_CONFIG.HeavySuppressionThreshold then
		s_Data.state = SuppressionState.BeingSuppressed
	elseif s_Data.level >= SUPPRESSION_CONFIG.MediumSuppressionThreshold then
		s_Data.state = SuppressionState.BeingSuppressed
	elseif s_Data.level >= SUPPRESSION_CONFIG.LightSuppressionThreshold then
		s_Data.state = SuppressionState.BeingSuppressed
	end
end

---Update suppression decay for all bots
---@param p_DeltaTime number
function SuppressionManager:UpdateSuppressionDecay(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	for l_BotName, l_Data in pairs(self.m_SuppressionData) do
		-- Decay suppression over time
		if l_Data.level > 0 then
			local s_Decay = SUPPRESSION_CONFIG.SuppressionDecayRate * p_DeltaTime

			-- Faster decay if in cover
			if l_Data.inCover then
				s_Decay = s_Decay * 2
			end

			l_Data.level = math.max(0, l_Data.level - s_Decay)

			-- Update state based on new level
			if l_Data.level <= 0 then
				l_Data.state = SuppressionState.None
				l_Data.sourceDirection = nil
			elseif l_Data.level < SUPPRESSION_CONFIG.LightSuppressionThreshold then
				l_Data.state = SuppressionState.Recovering
			end
		end
	end
end

---Get suppression penalties for a bot
---@param p_BotName string
---@return number accuracyPenalty, number speedPenalty
function SuppressionManager:GetSuppressionPenalties(p_BotName)
	local s_Data = self:GetSuppressionData(p_BotName)

	local s_AccuracyPenalty = 0
	local s_SpeedPenalty = 0

	if s_Data.level >= SUPPRESSION_CONFIG.HeavySuppressionThreshold then
		s_AccuracyPenalty = SUPPRESSION_CONFIG.AccuracyPenaltyHeavy
		s_SpeedPenalty = SUPPRESSION_CONFIG.SpeedPenaltyHeavy
	elseif s_Data.level >= SUPPRESSION_CONFIG.MediumSuppressionThreshold then
		s_AccuracyPenalty = SUPPRESSION_CONFIG.AccuracyPenaltyMedium
		s_SpeedPenalty = SUPPRESSION_CONFIG.SpeedPenaltyMedium
	elseif s_Data.level >= SUPPRESSION_CONFIG.LightSuppressionThreshold then
		s_AccuracyPenalty = SUPPRESSION_CONFIG.AccuracyPenaltyLight
		s_SpeedPenalty = 0
	end

	return s_AccuracyPenalty, s_SpeedPenalty
end

---Check if bot is suppressed
---@param p_BotName string
---@return boolean
function SuppressionManager:IsSuppressed(p_BotName)
	local s_Data = self:GetSuppressionData(p_BotName)
	return s_Data.level >= SUPPRESSION_CONFIG.LightSuppressionThreshold
end

---Check if bot is heavily suppressed (pinned)
---@param p_BotName string
---@return boolean
function SuppressionManager:IsPinned(p_BotName)
	local s_Data = self:GetSuppressionData(p_BotName)
	return s_Data.level >= SUPPRESSION_CONFIG.HeavySuppressionThreshold
end

---Get direction suppression is coming from
---@param p_BotName string
---@return Vec3|nil
function SuppressionManager:GetSuppressionDirection(p_BotName)
	local s_Data = self:GetSuppressionData(p_BotName)
	return s_Data.sourceDirection
end

-- =============================================
-- Suppressive Fire System
-- =============================================

---Start suppressive fire at a position
---@param p_Bot Bot
---@param p_TargetPosition Vec3
---@param p_Duration number|nil
function SuppressionManager:StartSuppressiveFire(p_Bot, p_TargetPosition, p_Duration)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name

	self.m_SuppressiveFire[s_BotName] = {
		targetPosition = p_TargetPosition,
		startTime = SharedUtils:GetTimeMS(),
		duration = p_Duration or SUPPRESSION_CONFIG.SuppressiveFireDuration,
		lastBurstTime = 0,
		spread = SUPPRESSION_CONFIG.SuppressiveFireSpread
	}

	m_Logger:Write("Bot " .. s_BotName .. " starting suppressive fire")

	-- Set bot state for suppression
	p_Bot.m_SquadTask = "suppress"
	p_Bot.m_SuppressTarget = p_TargetPosition
	p_Bot._Shoot = true
end

---Stop suppressive fire for a bot
---@param p_BotName string
function SuppressionManager:StopSuppressiveFire(p_BotName)
	self.m_SuppressiveFire[p_BotName] = nil
end

---Update suppressive fire for all bots
---@param p_DeltaTime number
function SuppressionManager:UpdateSuppressiveFire(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_ToRemove = {}

	for l_BotName, l_Task in pairs(self.m_SuppressiveFire) do
		-- Check if duration expired
		local s_ElapsedTime = (s_CurrentTime - l_Task.startTime) / 1000

		if s_ElapsedTime >= l_Task.duration then
			s_ToRemove[#s_ToRemove + 1] = l_BotName
		else
			-- Update aim point with spread
			self:UpdateSuppressiveFireAim(l_BotName, l_Task)
		end
	end

	-- Remove expired tasks
	for _, l_BotName in ipairs(s_ToRemove) do
		self.m_SuppressiveFire[l_BotName] = nil
		m_Logger:Write("Bot " .. l_BotName .. " stopping suppressive fire")
	end
end

---Update aim point for suppressive fire (adds spread)
---@param p_BotName string
---@param p_Task SuppressiveFireTask
function SuppressionManager:UpdateSuppressiveFireAim(p_BotName, p_Task)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Only update on burst intervals
	if (s_CurrentTime - p_Task.lastBurstTime) / 1000 < SUPPRESSION_CONFIG.SuppressiveFireBurstInterval then
		return
	end

	p_Task.lastBurstTime = s_CurrentTime

	-- Get bot
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return
	end

	local s_Bot = s_BotManager:GetBotByName(p_BotName)
	if not s_Bot then
		return
	end

	-- Calculate aim point with random spread
	local s_SpreadX = (math.random() - 0.5) * 2 * p_Task.spread
	local s_SpreadY = (math.random() - 0.5) * p_Task.spread * 0.5
	local s_SpreadZ = (math.random() - 0.5) * 2 * p_Task.spread

	local s_AimPoint = Vec3(
		p_Task.targetPosition.x + s_SpreadX,
		p_Task.targetPosition.y + s_SpreadY,
		p_Task.targetPosition.z + s_SpreadZ
	)

	-- Set bot's target aim point
	s_Bot.m_SuppressAimPoint = s_AimPoint
end

---Check if a bot is performing suppressive fire
---@param p_BotName string
---@return boolean
function SuppressionManager:IsSuppressing(p_BotName)
	return self.m_SuppressiveFire[p_BotName] ~= nil
end

-- =============================================
-- Event Handlers
-- =============================================

---Handle bullet collision near bots
---@param p_Hit table
function SuppressionManager:OnBulletCollision(p_Hit)
	-- This would be called when bullets pass near bots
	-- The actual VU event structure would need to be verified
	if not p_Hit or not p_Hit.position then
		return
	end

	-- Check for nearby bots and add suppression
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return
	end

	-- Get all bots and check distance
	-- This is a simplified version - real implementation would use spatial partitioning
	local s_BulletPos = p_Hit.position

	for l_TeamId = 1, 2 do
		local s_Bots = self:GetBotsOnTeam(l_TeamId)

		for _, l_Bot in ipairs(s_Bots) do
			if l_Bot.m_Player and l_Bot.m_Player.soldier then
				local s_BotPos = l_Bot.m_Player.soldier.worldTransform.trans
				local s_Distance = s_BotPos:Distance(s_BulletPos)

				if s_Distance < SUPPRESSION_CONFIG.MaxSuppressionDistance then
					-- Calculate suppression based on distance
					local s_DistanceFactor = 1 - (s_Distance / SUPPRESSION_CONFIG.MaxSuppressionDistance)
					local s_Suppression = SUPPRESSION_CONFIG.SuppressionPerBullet * s_DistanceFactor

					-- Calculate direction
					local s_Direction = Vec3(
						s_BulletPos.x - s_BotPos.x,
						s_BulletPos.y - s_BotPos.y,
						s_BulletPos.z - s_BotPos.z
					)

					self:AddSuppression(l_Bot.m_Player.name, s_Suppression, s_Direction)
				end
			end
		end
	end
end

---Handle bot update tick
---@param p_Bot Bot
---@param p_DeltaTime number
function SuppressionManager:OnBotUpdate(p_Bot, p_DeltaTime)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_Data = self:GetSuppressionData(s_BotName)

	-- Apply suppression effects to bot behavior
	if s_Data.state == SuppressionState.BeingSuppressed then
		self:ApplySuppressionBehavior(p_Bot, s_Data)
	end
end

---Apply suppression effects to bot behavior
---@param p_Bot Bot
---@param p_Data SuppressionData
function SuppressionManager:ApplySuppressionBehavior(p_Bot, p_Data)
	-- Heavily suppressed - bot should seek cover
	if p_Data.level >= SUPPRESSION_CONFIG.HeavySuppressionThreshold then
		-- Force bot to go prone or find cover
		if p_Bot.m_Player and p_Bot.m_Player.input then
			-- Signal to seek cover
			p_Bot.m_NeedsCover = true
			p_Bot.m_CoverDirection = p_Data.sourceDirection
		end
	end

	-- Store penalties on bot for state machine to use
	local s_AccPenalty, s_SpeedPenalty = self:GetSuppressionPenalties(p_Bot.m_Player.name)
	p_Bot.m_SuppressionAccuracyPenalty = s_AccPenalty
	p_Bot.m_SuppressionSpeedPenalty = s_SpeedPenalty
end

-- =============================================
-- Utility Functions
-- =============================================

---Get all bots on a team
---@param p_TeamId integer
---@return Bot[]
function SuppressionManager:GetBotsOnTeam(p_TeamId)
	local s_Bots = {}

	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return s_Bots
	end

	local s_Players = PlayerManager:GetPlayersByTeam(p_TeamId)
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

---Main update function (called from coordinator)
---@param p_DeltaTime number
function SuppressionManager:OnUpdate(p_DeltaTime)
	self:UpdateSuppressionDecay(p_DeltaTime)
	self:UpdateSuppressiveFire(p_DeltaTime)
end

-- Singleton
if g_SuppressionManager == nil then
	---@type SuppressionManager
	g_SuppressionManager = SuppressionManager()
end

return g_SuppressionManager
