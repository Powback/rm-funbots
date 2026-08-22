---@class TacticsManager
---@overload fun():TacticsManager
TacticsManager = class('TacticsManager')

---@type Logger
local m_Logger = Logger("TacticsManager", true)

-- Import tactical modules
local m_SuppressionManager = require('Server/AI/Tactics/SuppressionManager')
local m_BoundingOverwatch = require('Server/AI/Tactics/BoundingOverwatch')
local m_CoverSystem = require('Server/AI/Tactics/CoverSystem')
local m_VehicleCoordinator = require('Server/AI/Tactics/VehicleCoordinator')

-- Tactical situation assessment
local TacticalSituation = {
	Safe = "safe",                    -- No enemies nearby
	Contact = "contact",              -- Enemies spotted
	Engagement = "engagement",        -- Active firefight
	Suppressed = "suppressed",        -- Under heavy fire
	Flanking = "flanking",            -- Enemy flanking
	Overrun = "overrun",              -- Position compromised
}

-- Squad tactical modes
local TacticalMode = {
	Normal = "normal",                -- Standard behavior
	Assault = "assault",              -- Aggressive push
	Defense = "defense",              -- Hold position
	Stealth = "stealth",              -- Minimize contact
	Retreat = "retreat",              -- Fall back
}

function TacticsManager:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("TacticsManager initialized")
end

function TacticsManager:RegisterVars()
	-- Squad tactical states
	---@type table<string, SquadTacticalState>
	self.m_SquadStates = {}

	-- Active tactical operations
	---@type table<string, TacticalOperation>
	self.m_ActiveOperations = {}

	-- Threat tracking
	---@type table<integer, ThreatData[]>
	self.m_TeamThreats = {} -- [teamId] = array of threats

	-- Update timing
	self.m_LastUpdateTime = 0
	self.m_UpdateInterval = 0.1 -- 100ms tactical updates
end

---@class SquadTacticalState
---@field squadKey string
---@field teamId integer
---@field squadId integer
---@field situation string Current tactical situation
---@field mode string Current tactical mode
---@field threatDirection Vec3|nil
---@field lastContactTime number
---@field casualties integer Recent casualties
---@field ammoState string low/medium/high

---@class TacticalOperation
---@field type string Operation type
---@field squadKey string
---@field startTime number
---@field data table Operation-specific data

---@class ThreatData
---@field position Vec3
---@field strength number Estimated enemy strength
---@field lastSeen number
---@field direction Vec3|nil Movement direction

function TacticsManager:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('Player:Killed', self, self.OnPlayerKilled)
	Events:Subscribe('RMFunBots:EnemySpotted', self, self.OnEnemySpotted)
	Events:Subscribe('RMFunBots:SquadOrderReceived', self, self.OnSquadOrder)
end

-- =============================================
-- State Management
-- =============================================

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function TacticsManager:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Get or create squad tactical state
---@param p_TeamId integer
---@param p_SquadId integer
---@return SquadTacticalState
function TacticsManager:GetSquadState(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)

	if not self.m_SquadStates[s_Key] then
		self.m_SquadStates[s_Key] = {
			squadKey = s_Key,
			teamId = p_TeamId,
			squadId = p_SquadId,
			situation = TacticalSituation.Safe,
			mode = TacticalMode.Normal,
			threatDirection = nil,
			lastContactTime = 0,
			casualties = 0,
			ammoState = "high",
		}
	end

	return self.m_SquadStates[s_Key]
end

---Set squad tactical mode
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Mode string
function TacticsManager:SetSquadMode(p_TeamId, p_SquadId, p_Mode)
	local s_State = self:GetSquadState(p_TeamId, p_SquadId)
	local s_OldMode = s_State.mode
	s_State.mode = p_Mode

	if s_OldMode ~= p_Mode then
		m_Logger:Write("Squad " .. self:GetSquadKey(p_TeamId, p_SquadId) ..
			" mode changed: " .. s_OldMode .. " -> " .. p_Mode)

		-- Trigger mode-specific behaviors
		self:OnModeChanged(p_TeamId, p_SquadId, s_OldMode, p_Mode)
	end
end

---Handle mode change
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_OldMode string
---@param p_NewMode string
function TacticsManager:OnModeChanged(p_TeamId, p_SquadId, p_OldMode, p_NewMode)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	if p_NewMode == TacticalMode.Assault then
		-- Start aggressive movement
		for _, l_Bot in ipairs(s_Bots) do
			l_Bot.m_TacticalMode = "assault"
			l_Bot._Shoot = true
		end

	elseif p_NewMode == TacticalMode.Defense then
		-- Set up defensive positions
		for _, l_Bot in ipairs(s_Bots) do
			l_Bot.m_TacticalMode = "defense"
			-- Find cover for each bot
			if l_Bot.m_Player and l_Bot.m_Player.soldier then
				local s_CoverPos = m_CoverSystem:FindCover(l_Bot, nil, 20)
				if s_CoverPos then
					m_CoverSystem:MoveToCover(l_Bot, s_CoverPos)
				end
			end
		end

	elseif p_NewMode == TacticalMode.Retreat then
		-- Fall back behavior
		for _, l_Bot in ipairs(s_Bots) do
			l_Bot.m_TacticalMode = "retreat"
			l_Bot.m_FallingBack = true
		end

	elseif p_NewMode == TacticalMode.Stealth then
		-- Minimize engagement
		for _, l_Bot in ipairs(s_Bots) do
			l_Bot.m_TacticalMode = "stealth"
			l_Bot._Shoot = false -- Only shoot if directly engaged
		end
	end
end

-- =============================================
-- Situation Assessment
-- =============================================

---Update tactical situation for a squad
---@param p_TeamId integer
---@param p_SquadId integer
function TacticsManager:UpdateSituation(p_TeamId, p_SquadId)
	local s_State = self:GetSquadState(p_TeamId, p_SquadId)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Check suppression status
	local s_SuppressedCount = 0
	local s_TotalBots = #s_Bots

	for _, l_Bot in ipairs(s_Bots) do
		if l_Bot.m_Player then
			if m_SuppressionManager:IsSuppressed(l_Bot.m_Player.name) then
				s_SuppressedCount = s_SuppressedCount + 1
			end
		end
	end

	-- Determine situation
	local s_OldSituation = s_State.situation
	local s_NewSituation = TacticalSituation.Safe

	-- Check time since last contact
	local s_TimeSinceContact = (s_CurrentTime - s_State.lastContactTime) / 1000

	if s_SuppressedCount > s_TotalBots * 0.5 then
		s_NewSituation = TacticalSituation.Suppressed
	elseif s_State.casualties > 2 and s_TimeSinceContact < 30 then
		s_NewSituation = TacticalSituation.Overrun
	elseif s_SuppressedCount > 0 or s_TimeSinceContact < 5 then
		s_NewSituation = TacticalSituation.Engagement
	elseif s_TimeSinceContact < 30 then
		s_NewSituation = TacticalSituation.Contact
	end

	-- Check for flanking
	if s_State.threatDirection then
		-- Would need more complex logic to detect flanking
	end

	s_State.situation = s_NewSituation

	-- React to situation changes
	if s_OldSituation ~= s_NewSituation then
		self:OnSituationChanged(p_TeamId, p_SquadId, s_OldSituation, s_NewSituation)
	end
end

---React to situation change
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_OldSituation string
---@param p_NewSituation string
function TacticsManager:OnSituationChanged(p_TeamId, p_SquadId, p_OldSituation, p_NewSituation)
	local s_State = self:GetSquadState(p_TeamId, p_SquadId)

	m_Logger:Write("Squad " .. self:GetSquadKey(p_TeamId, p_SquadId) ..
		" situation: " .. p_OldSituation .. " -> " .. p_NewSituation)

	-- Auto-adjust mode based on situation
	if p_NewSituation == TacticalSituation.Suppressed then
		-- Find cover, start suppressive fire back
		self:StartCounterSuppression(p_TeamId, p_SquadId)

	elseif p_NewSituation == TacticalSituation.Overrun then
		-- Need to fall back
		if s_State.mode ~= TacticalMode.Defense then
			self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Retreat)
		end

	elseif p_NewSituation == TacticalSituation.Engagement then
		-- Start using tactical movement
		if s_State.mode == TacticalMode.Normal then
			self:ConsiderBoundingOverwatch(p_TeamId, p_SquadId)
		end

	elseif p_NewSituation == TacticalSituation.Safe then
		-- Reset tactical mode if in retreat
		if s_State.mode == TacticalMode.Retreat then
			self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Normal)
		end
	end
end

-- =============================================
-- Tactical Operations
-- =============================================

---Start counter-suppression fire
---@param p_TeamId integer
---@param p_SquadId integer
function TacticsManager:StartCounterSuppression(p_TeamId, p_SquadId)
	local s_State = self:GetSquadState(p_TeamId, p_SquadId)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	if not s_State.threatDirection then
		return
	end

	-- Assign roles: some seek cover, some provide suppressive fire
	local s_CoverCount = 0
	local s_SuppressCount = 0

	for i, l_Bot in ipairs(s_Bots) do
		if l_Bot.m_Player and l_Bot.m_Player.soldier then
			local s_BotPos = l_Bot.m_Player.soldier.worldTransform.trans

			if i % 2 == 0 then
				-- Every other bot provides suppressive fire
				local s_SuppressTarget = Vec3(
					s_BotPos.x + s_State.threatDirection.x * 50,
					s_BotPos.y + s_State.threatDirection.y * 50,
					s_BotPos.z + s_State.threatDirection.z * 50
				)
				m_SuppressionManager:StartSuppressiveFire(l_Bot, s_SuppressTarget, 3.0)
				s_SuppressCount = s_SuppressCount + 1
			else
				-- Others seek cover
				local s_CoverPos = m_CoverSystem:FindCover(l_Bot, s_State.threatDirection, 15)
				if s_CoverPos then
					m_CoverSystem:MoveToCover(l_Bot, s_CoverPos)
					s_CoverCount = s_CoverCount + 1
				end
			end
		end
	end

	m_Logger:Write("Counter-suppression: " .. s_SuppressCount .. " suppressing, " ..
		s_CoverCount .. " seeking cover")
end

---Consider starting bounding overwatch
---@param p_TeamId integer
---@param p_SquadId integer
function TacticsManager:ConsiderBoundingOverwatch(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)

	-- Check if already in a bounding overwatch maneuver
	if m_BoundingOverwatch:IsManeuverActive(s_Key) then
		return
	end

	local s_State = self:GetSquadState(p_TeamId, p_SquadId)

	-- Only use bounding overwatch if we have a direction to move and threat
	if not s_State.threatDirection then
		return
	end

	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)
	if #s_Bots < 4 then
		return -- Need at least 4 bots for effective bounding overwatch
	end

	-- Get center position of squad
	local s_CenterPos = self:GetSquadCenter(s_Bots)
	if not s_CenterPos then
		return
	end

	-- Target position is in the direction of threat
	local s_TargetPos = Vec3(
		s_CenterPos.x + s_State.threatDirection.x * 30,
		s_CenterPos.y,
		s_CenterPos.z + s_State.threatDirection.z * 30
	)

	m_BoundingOverwatch:StartManeuver(p_TeamId, p_SquadId, s_TargetPos, "successive")
end

---Start a flanking maneuver
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Direction string "left" or "right"
---@param p_TargetPosition Vec3
function TacticsManager:StartFlankingManeuver(p_TeamId, p_SquadId, p_Direction, p_TargetPosition)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	if #s_Bots < 2 then
		return
	end

	-- Split squad into flanking element and base of fire
	local s_FlankingBots = {}
	local s_BaseOfFireBots = {}

	for i, l_Bot in ipairs(s_Bots) do
		if i <= math.ceil(#s_Bots / 2) then
			s_FlankingBots[#s_FlankingBots + 1] = l_Bot
		else
			s_BaseOfFireBots[#s_BaseOfFireBots + 1] = l_Bot
		end
	end

	-- Calculate flank route
	local s_CenterPos = self:GetSquadCenter(s_Bots)
	if not s_CenterPos then
		return
	end

	local s_DirToTarget = g_RMFunBotsUtilities:GetDirection(s_CenterPos, p_TargetPosition)
	local s_FlankAngle = p_Direction == "left" and -math.pi / 2 or math.pi / 2
	local s_FlankDir = g_RMFunBotsUtilities:RotateY(s_DirToTarget, s_FlankAngle)

	-- Flank waypoint
	local s_FlankPos = Vec3(
		p_TargetPosition.x + s_FlankDir.x * 40,
		p_TargetPosition.y,
		p_TargetPosition.z + s_FlankDir.z * 40
	)

	-- Set up base of fire (suppressive fire)
	for _, l_Bot in ipairs(s_BaseOfFireBots) do
		m_SuppressionManager:StartSuppressiveFire(l_Bot, p_TargetPosition, 10.0)
	end

	-- Move flanking element
	for _, l_Bot in ipairs(s_FlankingBots) do
		l_Bot.m_FlankTarget = s_FlankPos
		l_Bot.m_TacticalTask = "flanking"
	end

	-- Store operation
	self.m_ActiveOperations[s_Key .. "_flank"] = {
		type = "flank",
		squadKey = s_Key,
		startTime = SharedUtils:GetTimeMS(),
		data = {
			direction = p_Direction,
			flankPosition = s_FlankPos,
			targetPosition = p_TargetPosition,
			flankingBots = s_FlankingBots,
			baseOfFireBots = s_BaseOfFireBots,
		}
	}

	m_Logger:Write("Flanking maneuver started: " .. p_Direction .. " flank")
end

---Start an assault
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_TargetPosition Vec3
function TacticsManager:StartAssault(p_TeamId, p_SquadId, p_TargetPosition)
	self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Assault)

	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	-- Set assault target for all bots
	for _, l_Bot in ipairs(s_Bots) do
		l_Bot.m_AssaultTarget = p_TargetPosition
		l_Bot.m_TacticalTask = "assault"
		l_Bot._Shoot = true
	end

	-- Start bounding overwatch toward target
	m_BoundingOverwatch:StartManeuver(p_TeamId, p_SquadId, p_TargetPosition, "successive")

	m_Logger:Write("Assault started toward target position")
end

-- =============================================
-- Vehicle Tactics Integration
-- =============================================

---Request vehicle support for squad
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_SupportType string "transport", "fire_support", "escort"
function TacticsManager:RequestVehicleSupport(p_TeamId, p_SquadId, p_SupportType)
	-- Find available vehicles on team
	local s_Vehicles = m_VehicleCoordinator:GetAvailableVehicles(p_TeamId)

	if #s_Vehicles == 0 then
		m_Logger:Write("No vehicles available for support request")
		return
	end

	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)
	local s_SquadPos = self:GetSquadCenter(s_Bots)

	if not s_SquadPos then
		return
	end

	-- Find closest suitable vehicle
	local s_BestVehicle = nil
	local s_BestDistance = math.huge

	for _, l_VehicleEntity in ipairs(s_Vehicles) do
		local s_VehiclePos = l_VehicleEntity.transform.trans
		local s_Distance = s_SquadPos:Distance(s_VehiclePos)

		if s_Distance < s_BestDistance then
			s_BestDistance = s_Distance
			s_BestVehicle = l_VehicleEntity
		end
	end

	if not s_BestVehicle then
		return
	end

	if p_SupportType == "transport" then
		-- Set up transport mission
		m_VehicleCoordinator:StartTransportMission(s_BestVehicle, s_SquadPos, nil) -- Destination TBD

	elseif p_SupportType == "fire_support" then
		-- Set vehicle to support mode
		local s_State = self:GetSquadState(p_TeamId, p_SquadId)
		if s_State.threatDirection then
			local s_TargetArea = Vec3(
				s_SquadPos.x + s_State.threatDirection.x * 50,
				s_SquadPos.y,
				s_SquadPos.z + s_State.threatDirection.z * 50
			)
			m_VehicleCoordinator:SetVehicleBehavior(s_BestVehicle, "support", { targetArea = s_TargetArea })
		end

	elseif p_SupportType == "escort" then
		-- Vehicle follows squad
		-- This would need convoy system integration
	end
end

-- =============================================
-- Utility Functions
-- =============================================

---Get bots in a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function TacticsManager:GetSquadBots(p_TeamId, p_SquadId)
	return g_RMFunBotsUtilities:GetBotsInSquad(p_TeamId, p_SquadId)
end

---Get center position of squad
---@param p_Bots Bot[]
---@return Vec3|nil
function TacticsManager:GetSquadCenter(p_Bots)
	local s_TotalX, s_TotalY, s_TotalZ = 0, 0, 0
	local s_Count = 0

	for _, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player and l_Bot.m_Player.soldier then
			local s_Pos = l_Bot.m_Player.soldier.worldTransform.trans
			s_TotalX = s_TotalX + s_Pos.x
			s_TotalY = s_TotalY + s_Pos.y
			s_TotalZ = s_TotalZ + s_Pos.z
			s_Count = s_Count + 1
		end
	end

	if s_Count == 0 then
		return nil
	end

	return Vec3(s_TotalX / s_Count, s_TotalY / s_Count, s_TotalZ / s_Count)
end

-- =============================================
-- Event Handlers
-- =============================================

---Main update loop
---@param p_DeltaTime number
function TacticsManager:OnUpdate(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Throttle updates
	if (s_CurrentTime - self.m_LastUpdateTime) / 1000 < self.m_UpdateInterval then
		return
	end
	self.m_LastUpdateTime = s_CurrentTime

	-- Update all squad situations
	for l_Key, l_State in pairs(self.m_SquadStates) do
		self:UpdateSituation(l_State.teamId, l_State.squadId)
	end

	-- Update tactical modules
	m_SuppressionManager:OnUpdate(p_DeltaTime)
	m_BoundingOverwatch:OnUpdate(p_DeltaTime)
	m_CoverSystem:OnUpdate(p_DeltaTime)
	m_VehicleCoordinator:OnUpdate(p_DeltaTime)

	-- Update active operations
	self:UpdateOperations(p_DeltaTime)

	-- Decay threat data
	self:DecayThreatData(p_DeltaTime)
end

---Update active operations
---@param p_DeltaTime number
function TacticsManager:UpdateOperations(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_ToRemove = {}

	for l_OpKey, l_Op in pairs(self.m_ActiveOperations) do
		local s_Elapsed = (s_CurrentTime - l_Op.startTime) / 1000

		if l_Op.type == "flank" then
			-- Check if flanking element reached position
			local s_FlankComplete = true
			for _, l_Bot in ipairs(l_Op.data.flankingBots) do
				if l_Bot.m_Player and l_Bot.m_Player.soldier then
					local s_Pos = l_Bot.m_Player.soldier.worldTransform.trans
					local s_Dist = s_Pos:Distance(l_Op.data.flankPosition)
					if s_Dist > 10 then
						s_FlankComplete = false
						break
					end
				end
			end

			if s_FlankComplete then
				-- Flanking element in position - assault!
				m_Logger:Write("Flanking element in position - commencing assault")
				for _, l_Bot in ipairs(l_Op.data.flankingBots) do
					l_Bot.m_TacticalTask = "assault"
					l_Bot.m_AssaultTarget = l_Op.data.targetPosition
				end

				-- Stop base of fire suppression
				for _, l_Bot in ipairs(l_Op.data.baseOfFireBots) do
					if l_Bot.m_Player then
						m_SuppressionManager:StopSuppressiveFire(l_Bot.m_Player.name)
					end
				end

				s_ToRemove[#s_ToRemove + 1] = l_OpKey
			end

			-- Timeout after 60 seconds
			if s_Elapsed > 60 then
				s_ToRemove[#s_ToRemove + 1] = l_OpKey
			end
		end
	end

	-- Remove completed operations
	for _, l_Key in ipairs(s_ToRemove) do
		self.m_ActiveOperations[l_Key] = nil
	end
end

---Handle player killed
---@param p_Player Player
function TacticsManager:OnPlayerKilled(p_Player)
	if not p_Player then
		return
	end

	-- Track casualties for squad
	local s_TeamId = p_Player.teamId
	local s_SquadId = p_Player.squadId

	if s_SquadId and s_SquadId > 0 then
		local s_State = self:GetSquadState(s_TeamId, s_SquadId)
		s_State.casualties = s_State.casualties + 1

		-- Decay casualties over time (not here, but mark contact time)
		s_State.lastContactTime = SharedUtils:GetTimeMS()
	end
end

---Handle enemy spotted
---@param p_SpotterBot Bot
---@param p_EnemyPosition Vec3
function TacticsManager:OnEnemySpotted(p_SpotterBot, p_EnemyPosition)
	if not p_SpotterBot or not p_SpotterBot.m_Player then
		return
	end

	local s_TeamId = p_SpotterBot.m_Player.teamId
	local s_SquadId = p_SpotterBot.m_Player.squadId

	if s_SquadId and s_SquadId > 0 then
		local s_State = self:GetSquadState(s_TeamId, s_SquadId)
		s_State.lastContactTime = SharedUtils:GetTimeMS()

		-- Calculate threat direction
		if p_SpotterBot.m_Player.soldier then
			local s_BotPos = p_SpotterBot.m_Player.soldier.worldTransform.trans
			s_State.threatDirection = g_RMFunBotsUtilities:GetDirection(s_BotPos, p_EnemyPosition)
		end

		-- Add to threat tracking
		if not self.m_TeamThreats[s_TeamId] then
			self.m_TeamThreats[s_TeamId] = {}
		end

		self.m_TeamThreats[s_TeamId][#self.m_TeamThreats[s_TeamId] + 1] = {
			position = p_EnemyPosition,
			strength = 1, -- Could be estimated from number of enemies
			lastSeen = SharedUtils:GetTimeMS(),
			direction = nil,
		}
	end
end

---Handle squad order from player
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Order string
---@param p_Data table|nil
function TacticsManager:OnSquadOrder(p_TeamId, p_SquadId, p_Order, p_Data)
	m_Logger:Write("Squad order received: " .. p_Order)

	if p_Order == "assault" and p_Data and p_Data.target then
		self:StartAssault(p_TeamId, p_SquadId, p_Data.target)

	elseif p_Order == "defend" then
		self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Defense)

	elseif p_Order == "flank_left" and p_Data and p_Data.target then
		self:StartFlankingManeuver(p_TeamId, p_SquadId, "left", p_Data.target)

	elseif p_Order == "flank_right" and p_Data and p_Data.target then
		self:StartFlankingManeuver(p_TeamId, p_SquadId, "right", p_Data.target)

	elseif p_Order == "retreat" then
		self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Retreat)

	elseif p_Order == "hold" then
		self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Defense)

	elseif p_Order == "move_out" then
		self:SetSquadMode(p_TeamId, p_SquadId, TacticalMode.Normal)
	end
end

---Decay threat data over time
---@param p_DeltaTime number
function TacticsManager:DecayThreatData(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_ThreatTimeout = 60000 -- 60 seconds

	for l_TeamId, l_Threats in pairs(self.m_TeamThreats) do
		local s_ValidThreats = {}
		for _, l_Threat in ipairs(l_Threats) do
			if (s_CurrentTime - l_Threat.lastSeen) < s_ThreatTimeout then
				s_ValidThreats[#s_ValidThreats + 1] = l_Threat
			end
		end
		self.m_TeamThreats[l_TeamId] = s_ValidThreats
	end

	-- Also decay squad casualties
	for l_Key, l_State in pairs(self.m_SquadStates) do
		-- Decay casualties slowly
		if l_State.casualties > 0 then
			local s_TimeSinceContact = (s_CurrentTime - l_State.lastContactTime) / 1000
			if s_TimeSinceContact > 120 then -- 2 minutes
				l_State.casualties = math.max(0, l_State.casualties - 1)
			end
		end
	end
end

-- Singleton
if g_TacticsManager == nil then
	---@type TacticsManager
	g_TacticsManager = TacticsManager()
end

return g_TacticsManager
