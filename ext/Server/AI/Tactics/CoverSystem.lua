---@class CoverSystem
---@overload fun():CoverSystem
CoverSystem = class('CoverSystem')

---@type Logger
local m_Logger = Logger("CoverSystem", true)

-- Cover types
local CoverType = {
	None = "none",
	Low = "low",           -- Crouch cover (walls, debris)
	High = "high",         -- Standing cover (full height walls)
	Concealment = "concealment", -- Visual cover only (bushes, smoke)
	Prone = "prone"        -- Going prone (anywhere)
}

-- Cover quality ratings
local CoverQuality = {
	Poor = 1,
	Adequate = 2,
	Good = 3,
	Excellent = 4
}

-- Configuration
local COVER_CONFIG = {
	-- Search parameters
	SearchRadius = 30,              -- How far to search for cover
	SearchAngle = 120,              -- Degrees of arc to search (centered on threat direction)
	MaxCoverPoints = 10,            -- Max cover points to evaluate

	-- Cover evaluation
	MinCoverHeight = 0.8,           -- Minimum height for crouch cover
	MaxDistanceFromThreat = 50,     -- Don't pick cover too far from threat
	MinDistanceFromThreat = 5,      -- Don't pick cover too close to threat
	PreferFlankingCover = true,     -- Prefer cover that allows flanking shots

	-- Timing
	CoverCheckInterval = 2.0,       -- How often to re-evaluate cover
	MinTimeInCover = 3.0,           -- Minimum time to stay in cover
	MaxTimeInCover = 15.0,          -- Maximum time before moving

	-- Behavior
	PeekDuration = 1.5,             -- How long to peek from cover
	PeekCooldown = 3.0,             -- Time between peeks
	SuppressedCoverTime = 5.0,      -- Extra time in cover when suppressed
}

function CoverSystem:__init()
	self:RegisterVars()
end

function CoverSystem:RegisterVars()
	-- Track bot cover states
	---@type table<string, CoverState>
	self.m_BotCoverStates = {}

	-- Cache known cover positions (cleared on level change)
	---@type CoverPosition[]
	self.m_CoverPositions = {}

	-- Track cover occupancy
	---@type table<string, string> -- coverPosId -> botName
	self.m_CoverOccupancy = {}
end

---@class CoverState
---@field inCover boolean
---@field coverPosition Vec3|nil
---@field coverType string
---@field coverQuality integer
---@field enteredCoverTime number
---@field lastPeekTime number
---@field isPeeking boolean
---@field threatDirection Vec3|nil

---@class CoverPosition
---@field id string
---@field position Vec3
---@field type string
---@field quality integer
---@field normalDirection Vec3  -- Direction the cover faces (perpendicular to cover)
---@field coverHeight number

-- =============================================
-- Cover State Management
-- =============================================

---Get or create cover state for a bot
---@param p_BotName string
---@return CoverState
function CoverSystem:GetCoverState(p_BotName)
	if not self.m_BotCoverStates[p_BotName] then
		self.m_BotCoverStates[p_BotName] = {
			inCover = false,
			coverPosition = nil,
			coverType = CoverType.None,
			coverQuality = 0,
			enteredCoverTime = 0,
			lastPeekTime = 0,
			isPeeking = false,
			threatDirection = nil
		}
	end
	return self.m_BotCoverStates[p_BotName]
end

---Check if bot is in cover
---@param p_BotName string
---@return boolean
function CoverSystem:IsInCover(p_BotName)
	local s_State = self:GetCoverState(p_BotName)
	return s_State.inCover
end

---Check if bot is peeking from cover
---@param p_BotName string
---@return boolean
function CoverSystem:IsPeeking(p_BotName)
	local s_State = self:GetCoverState(p_BotName)
	return s_State.isPeeking
end

-- =============================================
-- Cover Finding
-- =============================================

---Find best cover position for a bot
---@param p_Bot Bot
---@param p_ThreatDirection Vec3 Direction threat is coming from
---@param p_ThreatPosition Vec3|nil Specific threat position
---@return CoverPosition|nil
function CoverSystem:FindCover(p_Bot, p_ThreatDirection, p_ThreatPosition)
	if not p_Bot or not p_Bot.m_Player or not p_Bot.m_Player.soldier then
		return nil
	end

	local s_BotPosition = p_Bot.m_Player.soldier.worldTransform.trans
	local s_BotName = p_Bot.m_Player.name

	-- Get candidate cover positions
	local s_Candidates = self:GetCoverCandidates(s_BotPosition, p_ThreatDirection)

	if #s_Candidates == 0 then
		-- No pre-cached cover, try raycast-based search
		s_Candidates = self:SearchForCoverRaycast(s_BotPosition, p_ThreatDirection)
	end

	-- Score and sort candidates
	local s_ScoredCandidates = {}

	for _, l_Cover in ipairs(s_Candidates) do
		local s_Score = self:ScoreCoverPosition(l_Cover, s_BotPosition, p_ThreatDirection, p_ThreatPosition, s_BotName)

		if s_Score > 0 then
			s_ScoredCandidates[#s_ScoredCandidates + 1] = {
				cover = l_Cover,
				score = s_Score
			}
		end
	end

	-- Sort by score (highest first)
	table.sort(s_ScoredCandidates, function(a, b)
		return a.score > b.score
	end)

	-- Return best unoccupied cover
	for _, l_Scored in ipairs(s_ScoredCandidates) do
		if not self.m_CoverOccupancy[l_Scored.cover.id] then
			return l_Scored.cover
		end
	end

	-- All cover occupied, return best anyway
	if #s_ScoredCandidates > 0 then
		return s_ScoredCandidates[1].cover
	end

	return nil
end

---Get cover candidates near a position
---@param p_Position Vec3
---@param p_ThreatDirection Vec3
---@return CoverPosition[]
function CoverSystem:GetCoverCandidates(p_Position, p_ThreatDirection)
	local s_Candidates = {}

	for _, l_Cover in ipairs(self.m_CoverPositions) do
		local s_Distance = p_Position:Distance(l_Cover.position)

		if s_Distance <= COVER_CONFIG.SearchRadius then
			-- Check if cover is in the right direction (not towards threat)
			local s_CoverDirection = self:GetDirection(p_Position, l_Cover.position)
			local s_DotProduct = s_CoverDirection.x * p_ThreatDirection.x + s_CoverDirection.z * p_ThreatDirection.z

			-- We want cover that's perpendicular or away from threat
			if s_DotProduct < 0.5 then
				s_Candidates[#s_Candidates + 1] = l_Cover
			end
		end
	end

	return s_Candidates
end

---Search for cover using raycasts (fallback when no cached positions)
---@param p_Position Vec3
---@param p_ThreatDirection Vec3
---@return CoverPosition[]
function CoverSystem:SearchForCoverRaycast(p_Position, p_ThreatDirection)
	local s_Candidates = {}

	-- Generate search directions (perpendicular and away from threat)
	local s_SearchAngles = { -90, -60, -45, -30, 0, 30, 45, 60, 90, 120, 150, 180, -120, -150 }

	for _, l_AngleOffset in ipairs(s_SearchAngles) do
		local s_SearchDirection = self:RotateDirectionY(p_ThreatDirection, math.rad(l_AngleOffset))

		-- Cast rays at different distances
		for l_Distance = 5, COVER_CONFIG.SearchRadius, 5 do
			local s_TestPosition = Vec3(
				p_Position.x + s_SearchDirection.x * l_Distance,
				p_Position.y,
				p_Position.z + s_SearchDirection.z * l_Distance
			)

			-- Check if this position has cover
			local s_CoverInfo = self:EvaluatePositionForCover(s_TestPosition, p_ThreatDirection)

			if s_CoverInfo then
				s_Candidates[#s_Candidates + 1] = s_CoverInfo
			end

			-- Limit number of candidates
			if #s_Candidates >= COVER_CONFIG.MaxCoverPoints then
				break
			end
		end

		if #s_Candidates >= COVER_CONFIG.MaxCoverPoints then
			break
		end
	end

	return s_Candidates
end

---Evaluate if a position provides cover
---@param p_Position Vec3
---@param p_ThreatDirection Vec3
---@return CoverPosition|nil
function CoverSystem:EvaluatePositionForCover(p_Position, p_ThreatDirection)
	-- In a real implementation, this would use raycasts to check for physical cover
	-- For now, we create a synthetic cover position

	-- This is a placeholder - real implementation would raycast
	-- to find walls, debris, etc.

	local s_CoverId = string.format("cover_%.0f_%.0f_%.0f",
		p_Position.x, p_Position.y, p_Position.z)

	-- Simulate finding cover (in real implementation, check for physics objects)
	local s_HasCover = math.random() > 0.7 -- 30% chance of finding cover

	if s_HasCover then
		return {
			id = s_CoverId,
			position = p_Position,
			type = (math.random() > 0.5) and CoverType.Low or CoverType.High,
			quality = MathUtils:GetRandomInt(CoverQuality.Adequate, CoverQuality.Excellent),
			normalDirection = Vec3(-p_ThreatDirection.x, 0, -p_ThreatDirection.z),
			coverHeight = 1.0 + math.random() * 0.5
		}
	end

	return nil
end

---Score a cover position for a bot
---@param p_Cover CoverPosition
---@param p_BotPosition Vec3
---@param p_ThreatDirection Vec3
---@param p_ThreatPosition Vec3|nil
---@param p_BotName string
---@return number
function CoverSystem:ScoreCoverPosition(p_Cover, p_BotPosition, p_ThreatDirection, p_ThreatPosition, p_BotName)
	local s_Score = 0

	-- Base score from quality
	s_Score = s_Score + p_Cover.quality * 25

	-- Distance to cover (prefer closer)
	local s_DistanceToCover = p_BotPosition:Distance(p_Cover.position)
	s_Score = s_Score + math.max(0, 30 - s_DistanceToCover)

	-- Check if cover faces the threat
	local s_CoverToBot = self:GetDirection(p_Cover.position, p_BotPosition)
	local s_DotWithThreat = s_CoverToBot.x * p_ThreatDirection.x + s_CoverToBot.z * p_ThreatDirection.z

	if s_DotWithThreat > 0.5 then
		-- Cover is facing the threat (good)
		s_Score = s_Score + 30
	elseif s_DotWithThreat < -0.5 then
		-- Cover is facing away from threat (bad)
		s_Score = s_Score - 20
	end

	-- Prefer flanking positions
	if COVER_CONFIG.PreferFlankingCover and p_ThreatPosition then
		local s_AngleToThreat = self:GetAngleBetweenDirections(
			p_ThreatDirection,
			self:GetDirection(p_Cover.position, p_ThreatPosition)
		)

		-- Best angle is around 45-90 degrees (flanking)
		if s_AngleToThreat >= 30 and s_AngleToThreat <= 90 then
			s_Score = s_Score + 20
		end
	end

	-- Distance from threat
	if p_ThreatPosition then
		local s_DistanceFromThreat = p_Cover.position:Distance(p_ThreatPosition)

		if s_DistanceFromThreat < COVER_CONFIG.MinDistanceFromThreat then
			s_Score = s_Score - 50 -- Too close
		elseif s_DistanceFromThreat > COVER_CONFIG.MaxDistanceFromThreat then
			s_Score = s_Score - 20 -- Too far
		end
	end

	-- Penalty if occupied
	if self.m_CoverOccupancy[p_Cover.id] and self.m_CoverOccupancy[p_Cover.id] ~= p_BotName then
		s_Score = s_Score - 100
	end

	-- Cover type bonus
	if p_Cover.type == CoverType.High then
		s_Score = s_Score + 15
	elseif p_Cover.type == CoverType.Low then
		s_Score = s_Score + 10
	end

	return s_Score
end

-- =============================================
-- Cover Usage
-- =============================================

---Move bot to cover
---@param p_Bot Bot
---@param p_Cover CoverPosition
---@param p_ThreatDirection Vec3
function CoverSystem:MoveToCover(p_Bot, p_Cover, p_ThreatDirection)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_State = self:GetCoverState(s_BotName)

	-- Clear previous cover occupancy
	if s_State.coverPosition then
		local s_OldCoverId = self:GetCoverIdAtPosition(s_State.coverPosition)
		if s_OldCoverId and self.m_CoverOccupancy[s_OldCoverId] == s_BotName then
			self.m_CoverOccupancy[s_OldCoverId] = nil
		end
	end

	-- Set new cover state
	s_State.coverPosition = p_Cover.position
	s_State.coverType = p_Cover.type
	s_State.coverQuality = p_Cover.quality
	s_State.threatDirection = p_ThreatDirection
	s_State.inCover = false -- Will be true when bot reaches position

	-- Occupy the cover
	self.m_CoverOccupancy[p_Cover.id] = s_BotName

	-- Set bot movement target
	p_Bot.m_SquadTask = "move_to_cover"
	p_Bot.m_CoverTarget = p_Cover.position
	p_Bot.m_CoverType = p_Cover.type

	m_Logger:Write("Bot " .. s_BotName .. " moving to " .. p_Cover.type .. " cover")
end

---Called when bot reaches cover position
---@param p_Bot Bot
function CoverSystem:OnReachedCover(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_State = self:GetCoverState(s_BotName)

	s_State.inCover = true
	s_State.enteredCoverTime = SharedUtils:GetTimeMS()
	s_State.lastPeekTime = SharedUtils:GetTimeMS()
	s_State.isPeeking = false

	-- Set bot to crouch or prone based on cover type
	if s_State.coverType == CoverType.Low then
		p_Bot.m_SquadTask = "in_cover_low"
		-- Signal bot to crouch
	elseif s_State.coverType == CoverType.Prone then
		p_Bot.m_SquadTask = "in_cover_prone"
		-- Signal bot to go prone
	else
		p_Bot.m_SquadTask = "in_cover_high"
	end

	m_Logger:Write("Bot " .. s_BotName .. " in cover")
end

---Leave cover
---@param p_Bot Bot
function CoverSystem:LeaveCover(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_State = self:GetCoverState(s_BotName)

	-- Clear occupancy
	if s_State.coverPosition then
		local s_CoverId = self:GetCoverIdAtPosition(s_State.coverPosition)
		if s_CoverId then
			self.m_CoverOccupancy[s_CoverId] = nil
		end
	end

	-- Reset state
	s_State.inCover = false
	s_State.coverPosition = nil
	s_State.coverType = CoverType.None
	s_State.isPeeking = false

	m_Logger:Write("Bot " .. s_BotName .. " leaving cover")
end

---Peek from cover to engage
---@param p_Bot Bot
function CoverSystem:StartPeek(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_State = self:GetCoverState(s_BotName)

	if not s_State.inCover then
		return
	end

	s_State.isPeeking = true
	s_State.lastPeekTime = SharedUtils:GetTimeMS()

	-- Set bot task
	p_Bot.m_SquadTask = "peeking"
	p_Bot._Shoot = true

	m_Logger:Write("Bot " .. s_BotName .. " peeking from cover")
end

---Stop peeking, return to full cover
---@param p_Bot Bot
function CoverSystem:StopPeek(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name
	local s_State = self:GetCoverState(s_BotName)

	s_State.isPeeking = false

	-- Return to cover task
	if s_State.coverType == CoverType.Low then
		p_Bot.m_SquadTask = "in_cover_low"
	else
		p_Bot.m_SquadTask = "in_cover_high"
	end
end

-- =============================================
-- Update Logic
-- =============================================

---Main update function
---@param p_DeltaTime number
function CoverSystem:OnUpdate(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	for l_BotName, l_State in pairs(self.m_BotCoverStates) do
		if l_State.inCover then
			self:UpdateBotInCover(l_BotName, l_State, s_CurrentTime)
		end
	end
end

---Update a bot that's in cover
---@param p_BotName string
---@param p_State CoverState
---@param p_CurrentTime number
function CoverSystem:UpdateBotInCover(p_BotName, p_State, p_CurrentTime)
	local s_TimeInCover = (p_CurrentTime - p_State.enteredCoverTime) / 1000
	local s_TimeSincePeek = (p_CurrentTime - p_State.lastPeekTime) / 1000

	local s_Bot = self:GetBot(p_BotName)
	if not s_Bot then
		return
	end

	-- Check if should peek
	if p_State.isPeeking then
		-- Check if peek duration expired
		if s_TimeSincePeek >= COVER_CONFIG.PeekDuration then
			self:StopPeek(s_Bot)
		end
	else
		-- Check if should start peeking
		if s_TimeSincePeek >= COVER_CONFIG.PeekCooldown then
			-- Check if bot has a target to engage
			if s_Bot._TargetPlayer or s_Bot.m_AttackTarget then
				self:StartPeek(s_Bot)
			end
		end
	end

	-- Check if should leave cover
	if s_TimeInCover >= COVER_CONFIG.MaxTimeInCover then
		-- Check if suppressed (stay longer)
		local s_SuppressionManager = require('AI/Tactics/SuppressionManager')
		if s_SuppressionManager and s_SuppressionManager:IsSuppressed(p_BotName) then
			-- Stay in cover longer
			p_State.enteredCoverTime = p_CurrentTime - (COVER_CONFIG.MaxTimeInCover - COVER_CONFIG.SuppressedCoverTime) * 1000
		else
			-- Time to move
			self:LeaveCover(s_Bot)
		end
	end
end

-- =============================================
-- Utility Functions
-- =============================================

---Get direction vector from one position to another
---@param p_From Vec3
---@param p_To Vec3
---@return Vec3
function CoverSystem:GetDirection(p_From, p_To)
	local dx = p_To.x - p_From.x
	local dy = p_To.y - p_From.y
	local dz = p_To.z - p_From.z
	local length = math.sqrt(dx * dx + dy * dy + dz * dz)

	if length < 0.001 then
		return Vec3(0, 0, 1)
	end

	return Vec3(dx / length, dy / length, dz / length)
end

---Rotate a direction around Y axis
---@param p_Direction Vec3
---@param p_Angle number Radians
---@return Vec3
function CoverSystem:RotateDirectionY(p_Direction, p_Angle)
	local cos = math.cos(p_Angle)
	local sin = math.sin(p_Angle)
	return Vec3(
		p_Direction.x * cos - p_Direction.z * sin,
		p_Direction.y,
		p_Direction.x * sin + p_Direction.z * cos
	)
end

---Get angle between two directions (degrees)
---@param p_Dir1 Vec3
---@param p_Dir2 Vec3
---@return number
function CoverSystem:GetAngleBetweenDirections(p_Dir1, p_Dir2)
	local s_Dot = p_Dir1.x * p_Dir2.x + p_Dir1.y * p_Dir2.y + p_Dir1.z * p_Dir2.z
	s_Dot = math.max(-1, math.min(1, s_Dot)) -- Clamp to valid range
	return math.deg(math.acos(s_Dot))
end

---Get cover ID at a position
---@param p_Position Vec3
---@return string|nil
function CoverSystem:GetCoverIdAtPosition(p_Position)
	for _, l_Cover in ipairs(self.m_CoverPositions) do
		if l_Cover.position:Distance(p_Position) < 1.0 then
			return l_Cover.id
		end
	end
	return nil
end

---Get a bot by name
---@param p_BotName string
---@return Bot|nil
function CoverSystem:GetBot(p_BotName)
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if s_Success and s_BotManager then
		return s_BotManager:GetBotByName(p_BotName)
	end

	return nil
end

---Clear all cover data (on level change)
function CoverSystem:OnLevelDestroy()
	self.m_BotCoverStates = {}
	self.m_CoverPositions = {}
	self.m_CoverOccupancy = {}
end

-- Singleton
if g_CoverSystem == nil then
	---@type CoverSystem
	g_CoverSystem = CoverSystem()
end

return g_CoverSystem
