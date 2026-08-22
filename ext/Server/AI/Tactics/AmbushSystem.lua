---@class AmbushSystem
---@overload fun():AmbushSystem
AmbushSystem = class('AmbushSystem')

---@type Logger
local m_Logger = Logger("AmbushSystem", true)

-- Ambush types
local AmbushType = {
	Linear = "linear",           -- Along a road/path
	LShaped = "l_shaped",        -- L-shaped with crossfire
	VShaped = "v_shaped",        -- V-shaped convergent fire
	Box = "box",                 -- Four-sided kill zone
	Hasty = "hasty",             -- Quick opportunistic ambush
}

-- Ambush phases
local AmbushPhase = {
	Setup = "setup",             -- Moving to positions
	Ready = "ready",             -- In position, waiting
	Triggered = "triggered",     -- Ambush sprung
	Exploitation = "exploitation", -- Following up
	Withdrawal = "withdrawal",   -- Breaking contact
}

-- Configuration
local AMBUSH_CONFIG = {
	TriggerDistance = 25,        -- Distance to trigger ambush
	KillZoneLength = 50,         -- Length of kill zone
	KillZoneWidth = 30,          -- Width of kill zone
	InitialBurstTime = 5.0,      -- Seconds of initial heavy fire
	HoldFireTime = 10.0,         -- Max time to hold fire before abort
	WithdrawalDelay = 3.0,       -- Seconds after exploitation to withdraw
	MinAmbushers = 3,            -- Minimum bots for ambush
}

function AmbushSystem:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("AmbushSystem initialized")
end

function AmbushSystem:RegisterVars()
	-- Active ambushes
	---@type table<string, AmbushOperation>
	self.m_Ambushes = {}

	-- Known patrol routes (for planning)
	---@type table<integer, PatrolRoute[]>
	self.m_KnownRoutes = {} -- [teamId] = routes enemy uses
end

---@class AmbushOperation
---@field id string
---@field squadKey string
---@field teamId integer
---@field squadId integer
---@field type string Ambush type
---@field phase string Current phase
---@field killZoneCenter Vec3
---@field killZoneDirection Vec3 Direction enemies expected to travel
---@field positions AmbushPosition[]
---@field triggerBot string|nil Bot name who triggers
---@field startTime number
---@field phaseStartTime number
---@field targetsInKillZone Player[]
---@field initialTargetCount integer

---@class AmbushPosition
---@field bot Bot
---@field position Vec3
---@field facingDirection Vec3
---@field role string initiator, support, security, cutoff
---@field inPosition boolean
---@field holdingFire boolean

---@class PatrolRoute
---@field waypoints Vec3[]
---@field lastSeen number
---@field frequency number How often used

function AmbushSystem:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('RMFunBots:EnemyMovement', self, self.OnEnemyMovement)
end

-- =============================================
-- Ambush Planning
-- =============================================

---Set up an ambush
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_KillZoneCenter Vec3
---@param p_ExpectedDirection Vec3 Direction enemies will approach from
---@param p_Type string|nil Ambush type
---@return boolean Success
function AmbushSystem:SetupAmbush(p_TeamId, p_SquadId, p_KillZoneCenter, p_ExpectedDirection, p_Type)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	if #s_Bots < AMBUSH_CONFIG.MinAmbushers then
		m_Logger:Write("Not enough bots for ambush: " .. #s_Bots)
		return false
	end

	local s_Type = p_Type or self:SelectAmbushType(#s_Bots, p_KillZoneCenter)

	-- Create operation
	local s_Operation = {
		id = s_Key .. "_" .. tostring(SharedUtils:GetTimeMS()),
		squadKey = s_Key,
		teamId = p_TeamId,
		squadId = p_SquadId,
		type = s_Type,
		phase = AmbushPhase.Setup,
		killZoneCenter = p_KillZoneCenter,
		killZoneDirection = p_ExpectedDirection,
		positions = {},
		triggerBot = nil,
		startTime = SharedUtils:GetTimeMS(),
		phaseStartTime = SharedUtils:GetTimeMS(),
		targetsInKillZone = {},
		initialTargetCount = 0,
	}

	-- Calculate positions based on type
	self:CalculatePositions(s_Operation, s_Bots)

	-- Start moving bots to positions
	self:MoveToPositions(s_Operation)

	self.m_Ambushes[s_Key] = s_Operation

	m_Logger:Write("Ambush setup started: " .. s_Type .. " with " .. #s_Bots .. " bots")
	return true
end

---Select ambush type based on conditions
---@param p_BotCount integer
---@param p_Location Vec3
---@return string
function AmbushSystem:SelectAmbushType(p_BotCount, p_Location)
	if p_BotCount >= 8 then
		return AmbushType.Box
	elseif p_BotCount >= 6 then
		return AmbushType.LShaped
	elseif p_BotCount >= 4 then
		return AmbushType.VShaped
	else
		return AmbushType.Linear
	end
end

---Calculate positions for ambush
---@param p_Operation AmbushOperation
---@param p_Bots Bot[]
function AmbushSystem:CalculatePositions(p_Operation, p_Bots)
	local s_Center = p_Operation.killZoneCenter
	local s_Dir = p_Operation.killZoneDirection
	local s_Right = Vec3(-s_Dir.z, 0, s_Dir.x)

	local s_HalfLength = AMBUSH_CONFIG.KillZoneLength / 2
	local s_HalfWidth = AMBUSH_CONFIG.KillZoneWidth / 2

	if p_Operation.type == AmbushType.Linear then
		self:CalculateLinearPositions(p_Operation, p_Bots, s_Center, s_Dir, s_Right, s_HalfLength)

	elseif p_Operation.type == AmbushType.LShaped then
		self:CalculateLShapedPositions(p_Operation, p_Bots, s_Center, s_Dir, s_Right, s_HalfLength, s_HalfWidth)

	elseif p_Operation.type == AmbushType.VShaped then
		self:CalculateVShapedPositions(p_Operation, p_Bots, s_Center, s_Dir, s_Right, s_HalfLength, s_HalfWidth)

	elseif p_Operation.type == AmbushType.Box then
		self:CalculateBoxPositions(p_Operation, p_Bots, s_Center, s_Dir, s_Right, s_HalfLength, s_HalfWidth)

	else -- Hasty
		self:CalculateHastyPositions(p_Operation, p_Bots, s_Center, s_Dir, s_Right)
	end
end

---Linear ambush: all on one side
---@param p_Operation AmbushOperation
---@param p_Bots Bot[]
---@param p_Center Vec3
---@param p_Dir Vec3
---@param p_Right Vec3
---@param p_HalfLength number
function AmbushSystem:CalculateLinearPositions(p_Operation, p_Bots, p_Center, p_Dir, p_Right, p_HalfLength)
	local s_Spacing = AMBUSH_CONFIG.KillZoneLength / (#p_Bots + 1)

	for i, l_Bot in ipairs(p_Bots) do
		local s_Offset = -p_HalfLength + (i * s_Spacing)
		local s_Pos = Vec3(
			p_Center.x + p_Dir.x * s_Offset + p_Right.x * 15, -- 15m off to the side
			p_Center.y,
			p_Center.z + p_Dir.z * s_Offset + p_Right.z * 15
		)

		local s_Role = "support"
		if i == math.ceil(#p_Bots / 2) then
			s_Role = "initiator"
			p_Operation.triggerBot = l_Bot.m_Player and l_Bot.m_Player.name or nil
		elseif i == 1 or i == #p_Bots then
			s_Role = "security"
		end

		p_Operation.positions[#p_Operation.positions + 1] = {
			bot = l_Bot,
			position = s_Pos,
			facingDirection = Vec3(-p_Right.x, 0, -p_Right.z), -- Face kill zone
			role = s_Role,
			inPosition = false,
			holdingFire = true,
		}
	end
end

---L-shaped ambush: two perpendicular elements
---@param p_Operation AmbushOperation
---@param p_Bots Bot[]
---@param p_Center Vec3
---@param p_Dir Vec3
---@param p_Right Vec3
---@param p_HalfLength number
---@param p_HalfWidth number
function AmbushSystem:CalculateLShapedPositions(p_Operation, p_Bots, p_Center, p_Dir, p_Right, p_HalfLength, p_HalfWidth)
	local s_HalfCount = math.floor(#p_Bots / 2)

	-- Long arm (parallel to direction)
	for i = 1, s_HalfCount do
		local s_Offset = -p_HalfLength + (i * (AMBUSH_CONFIG.KillZoneLength / (s_HalfCount + 1)))
		local s_Pos = Vec3(
			p_Center.x + p_Dir.x * s_Offset + p_Right.x * p_HalfWidth,
			p_Center.y,
			p_Center.z + p_Dir.z * s_Offset + p_Right.z * p_HalfWidth
		)

		local s_Role = i == math.ceil(s_HalfCount / 2) and "initiator" or "support"
		if s_Role == "initiator" then
			p_Operation.triggerBot = p_Bots[i].m_Player and p_Bots[i].m_Player.name or nil
		end

		p_Operation.positions[#p_Operation.positions + 1] = {
			bot = p_Bots[i],
			position = s_Pos,
			facingDirection = Vec3(-p_Right.x, 0, -p_Right.z),
			role = s_Role,
			inPosition = false,
			holdingFire = true,
		}
	end

	-- Short arm (perpendicular, at end)
	local s_ShortArmStart = Vec3(
		p_Center.x + p_Dir.x * p_HalfLength,
		p_Center.y,
		p_Center.z + p_Dir.z * p_HalfLength
	)

	for i = s_HalfCount + 1, #p_Bots do
		local s_Index = i - s_HalfCount
		local s_Offset = s_Index * (p_HalfWidth / (#p_Bots - s_HalfCount + 1))
		local s_Pos = Vec3(
			s_ShortArmStart.x + p_Right.x * s_Offset,
			s_ShortArmStart.y,
			s_ShortArmStart.z + p_Right.z * s_Offset
		)

		local s_Role = i == #p_Bots and "cutoff" or "support"

		p_Operation.positions[#p_Operation.positions + 1] = {
			bot = p_Bots[i],
			position = s_Pos,
			facingDirection = Vec3(-p_Dir.x, 0, -p_Dir.z), -- Face back along path
			role = s_Role,
			inPosition = false,
			holdingFire = true,
		}
	end
end

---V-shaped ambush: convergent fire
---@param p_Operation AmbushOperation
---@param p_Bots Bot[]
---@param p_Center Vec3
---@param p_Dir Vec3
---@param p_Right Vec3
---@param p_HalfLength number
---@param p_HalfWidth number
function AmbushSystem:CalculateVShapedPositions(p_Operation, p_Bots, p_Center, p_Dir, p_Right, p_HalfLength, p_HalfWidth)
	local s_HalfCount = math.floor(#p_Bots / 2)

	-- Apex is at the back of the kill zone
	local s_Apex = Vec3(
		p_Center.x + p_Dir.x * p_HalfLength,
		p_Center.y,
		p_Center.z + p_Dir.z * p_HalfLength
	)

	-- Left arm
	for i = 1, s_HalfCount do
		local s_T = i / s_HalfCount
		local s_Pos = Vec3(
			s_Apex.x - p_Dir.x * p_HalfLength * s_T - p_Right.x * p_HalfWidth * s_T,
			s_Apex.y,
			s_Apex.z - p_Dir.z * p_HalfLength * s_T - p_Right.z * p_HalfWidth * s_T
		)

		local s_Role = i == 1 and "initiator" or "support"
		if s_Role == "initiator" then
			p_Operation.triggerBot = p_Bots[i].m_Player and p_Bots[i].m_Player.name or nil
		end

		-- Face toward center of kill zone
		local s_FaceDir = Vec3(
			p_Center.x - s_Pos.x,
			0,
			p_Center.z - s_Pos.z
		)
		local s_FaceLen = math.sqrt(s_FaceDir.x^2 + s_FaceDir.z^2)
		if s_FaceLen > 0 then
			s_FaceDir = Vec3(s_FaceDir.x / s_FaceLen, 0, s_FaceDir.z / s_FaceLen)
		end

		p_Operation.positions[#p_Operation.positions + 1] = {
			bot = p_Bots[i],
			position = s_Pos,
			facingDirection = s_FaceDir,
			role = s_Role,
			inPosition = false,
			holdingFire = true,
		}
	end

	-- Right arm
	for i = s_HalfCount + 1, #p_Bots do
		local s_Index = i - s_HalfCount
		local s_T = s_Index / (#p_Bots - s_HalfCount)
		local s_Pos = Vec3(
			s_Apex.x - p_Dir.x * p_HalfLength * s_T + p_Right.x * p_HalfWidth * s_T,
			s_Apex.y,
			s_Apex.z - p_Dir.z * p_HalfLength * s_T + p_Right.z * p_HalfWidth * s_T
		)

		local s_Role = i == #p_Bots and "security" or "support"

		local s_FaceDir = Vec3(
			p_Center.x - s_Pos.x,
			0,
			p_Center.z - s_Pos.z
		)
		local s_FaceLen = math.sqrt(s_FaceDir.x^2 + s_FaceDir.z^2)
		if s_FaceLen > 0 then
			s_FaceDir = Vec3(s_FaceDir.x / s_FaceLen, 0, s_FaceDir.z / s_FaceLen)
		end

		p_Operation.positions[#p_Operation.positions + 1] = {
			bot = p_Bots[i],
			position = s_Pos,
			facingDirection = s_FaceDir,
			role = s_Role,
			inPosition = false,
			holdingFire = true,
		}
	end
end

---Box ambush: four-sided kill zone
---@param p_Operation AmbushOperation
---@param p_Bots Bot[]
---@param p_Center Vec3
---@param p_Dir Vec3
---@param p_Right Vec3
---@param p_HalfLength number
---@param p_HalfWidth number
function AmbushSystem:CalculateBoxPositions(p_Operation, p_Bots, p_Center, p_Dir, p_Right, p_HalfLength, p_HalfWidth)
	local s_QuarterCount = math.floor(#p_Bots / 4)
	local s_Remainder = #p_Bots % 4

	-- Four sides: front, back, left, right
	local s_Sides = {
		{ offset = Vec3(p_Dir.x * p_HalfLength, 0, p_Dir.z * p_HalfLength), face = Vec3(-p_Dir.x, 0, -p_Dir.z) },
		{ offset = Vec3(-p_Dir.x * p_HalfLength, 0, -p_Dir.z * p_HalfLength), face = Vec3(p_Dir.x, 0, p_Dir.z) },
		{ offset = Vec3(p_Right.x * p_HalfWidth, 0, p_Right.z * p_HalfWidth), face = Vec3(-p_Right.x, 0, -p_Right.z) },
		{ offset = Vec3(-p_Right.x * p_HalfWidth, 0, -p_Right.z * p_HalfWidth), face = Vec3(p_Right.x, 0, p_Right.z) },
	}

	local s_BotIndex = 1
	for s_SideIndex, s_Side in ipairs(s_Sides) do
		local s_Count = s_QuarterCount
		if s_SideIndex <= s_Remainder then
			s_Count = s_Count + 1
		end

		for i = 1, s_Count do
			if s_BotIndex > #p_Bots then break end

			local s_T = (i - 0.5) / s_Count - 0.5 -- -0.5 to 0.5
			local s_Parallel = s_SideIndex <= 2 and p_Right or p_Dir
			local s_ParallelLength = s_SideIndex <= 2 and p_HalfWidth or p_HalfLength

			local s_Pos = Vec3(
				p_Center.x + s_Side.offset.x + s_Parallel.x * s_ParallelLength * s_T * 2,
				p_Center.y,
				p_Center.z + s_Side.offset.z + s_Parallel.z * s_ParallelLength * s_T * 2
			)

			local s_Role = "support"
			if s_SideIndex == 1 and i == 1 then
				s_Role = "initiator"
				p_Operation.triggerBot = p_Bots[s_BotIndex].m_Player and p_Bots[s_BotIndex].m_Player.name or nil
			elseif s_SideIndex == 2 then
				s_Role = "cutoff"
			end

			p_Operation.positions[#p_Operation.positions + 1] = {
				bot = p_Bots[s_BotIndex],
				position = s_Pos,
				facingDirection = s_Side.face,
				role = s_Role,
				inPosition = false,
				holdingFire = true,
			}

			s_BotIndex = s_BotIndex + 1
		end
	end
end

---Hasty ambush: quick setup
---@param p_Operation AmbushOperation
---@param p_Bots Bot[]
---@param p_Center Vec3
---@param p_Dir Vec3
---@param p_Right Vec3
function AmbushSystem:CalculateHastyPositions(p_Operation, p_Bots, p_Center, p_Dir, p_Right)
	-- Just spread out perpendicular to expected approach
	local s_Spacing = 10
	local s_TotalWidth = (# p_Bots - 1) * s_Spacing
	local s_StartOffset = -s_TotalWidth / 2

	for i, l_Bot in ipairs(p_Bots) do
		local s_Offset = s_StartOffset + (i - 1) * s_Spacing
		local s_Pos = Vec3(
			p_Center.x + p_Right.x * s_Offset,
			p_Center.y,
			p_Center.z + p_Right.z * s_Offset
		)

		local s_Role = i == math.ceil(#p_Bots / 2) and "initiator" or "support"
		if s_Role == "initiator" then
			p_Operation.triggerBot = l_Bot.m_Player and l_Bot.m_Player.name or nil
		end

		p_Operation.positions[#p_Operation.positions + 1] = {
			bot = l_Bot,
			position = s_Pos,
			facingDirection = p_Dir, -- Face expected direction
			role = s_Role,
			inPosition = false,
			holdingFire = true,
		}
	end
end

-- =============================================
-- Ambush Execution
-- =============================================

---Move bots to ambush positions
---@param p_Operation AmbushOperation
function AmbushSystem:MoveToPositions(p_Operation)
	for _, l_Pos in ipairs(p_Operation.positions) do
		l_Pos.bot.m_AmbushPosition = l_Pos.position
		l_Pos.bot.m_AmbushFacing = l_Pos.facingDirection
		l_Pos.bot.m_TacticalTask = "ambush_setup"
		l_Pos.bot._Shoot = false -- Hold fire
	end
end

---Check if all bots are in position
---@param p_Operation AmbushOperation
---@return boolean
function AmbushSystem:AllInPosition(p_Operation)
	for _, l_Pos in ipairs(p_Operation.positions) do
		if not l_Pos.inPosition then
			if l_Pos.bot.m_Player and l_Pos.bot.m_Player.soldier then
				local s_BotPos = l_Pos.bot.m_Player.soldier.worldTransform.trans
				local s_Distance = s_BotPos:Distance(l_Pos.position)
				if s_Distance <= 3 then
					l_Pos.inPosition = true
				else
					return false
				end
			end
		end
	end
	return true
end

---Trigger the ambush
---@param p_Operation AmbushOperation
function AmbushSystem:TriggerAmbush(p_Operation)
	p_Operation.phase = AmbushPhase.Triggered
	p_Operation.phaseStartTime = SharedUtils:GetTimeMS()
	p_Operation.initialTargetCount = #p_Operation.targetsInKillZone

	-- All bots open fire
	for _, l_Pos in ipairs(p_Operation.positions) do
		l_Pos.holdingFire = false
		l_Pos.bot._Shoot = true
		l_Pos.bot.m_TacticalTask = "ambush_fire"

		-- Focus fire on kill zone
		if #p_Operation.targetsInKillZone > 0 then
			-- Target assignment logic
			local s_TargetIndex = math.random(1, #p_Operation.targetsInKillZone)
			l_Pos.bot.m_ForcedTarget = p_Operation.targetsInKillZone[s_TargetIndex]
		end
	end

	m_Logger:Write("AMBUSH TRIGGERED! Targets: " .. p_Operation.initialTargetCount)

	-- Fire event for other systems
	Events:Dispatch('RMFunBots:AmbushTriggered', p_Operation.teamId, p_Operation.squadId, p_Operation.killZoneCenter)
end

---Check for targets in kill zone
---@param p_Operation AmbushOperation
---@return Player[]
function AmbushSystem:GetTargetsInKillZone(p_Operation)
	local s_Targets = {}
	local s_Players = PlayerManager:GetPlayers()

	for _, l_Player in ipairs(s_Players) do
		if l_Player and l_Player.soldier and l_Player.teamId ~= p_Operation.teamId then
			local s_Pos = l_Player.soldier.worldTransform.trans
			local s_Distance = s_Pos:Distance(p_Operation.killZoneCenter)

			if s_Distance <= math.max(AMBUSH_CONFIG.KillZoneLength, AMBUSH_CONFIG.KillZoneWidth) / 2 then
				s_Targets[#s_Targets + 1] = l_Player
			end
		end
	end

	return s_Targets
end

---Transition to exploitation phase
---@param p_Operation AmbushOperation
function AmbushSystem:StartExploitation(p_Operation)
	p_Operation.phase = AmbushPhase.Exploitation
	p_Operation.phaseStartTime = SharedUtils:GetTimeMS()

	-- Assault team moves into kill zone
	for _, l_Pos in ipairs(p_Operation.positions) do
		if l_Pos.role == "support" or l_Pos.role == "initiator" then
			l_Pos.bot.m_TacticalTask = "ambush_assault"
			-- Move toward kill zone center
			l_Pos.bot.m_AssaultTarget = p_Operation.killZoneCenter
		else
			-- Security and cutoff stay in position
			l_Pos.bot.m_TacticalTask = "ambush_security"
		end
	end

	m_Logger:Write("Exploitation phase started")
end

---Begin withdrawal
---@param p_Operation AmbushOperation
function AmbushSystem:StartWithdrawal(p_Operation)
	p_Operation.phase = AmbushPhase.Withdrawal
	p_Operation.phaseStartTime = SharedUtils:GetTimeMS()

	-- All bots break contact
	for _, l_Pos in ipairs(p_Operation.positions) do
		l_Pos.bot.m_TacticalTask = "ambush_withdraw"
		l_Pos.bot.m_FallingBack = true

		-- Calculate withdrawal direction (away from kill zone)
		local s_WithdrawDir = Vec3(
			l_Pos.position.x - p_Operation.killZoneCenter.x,
			0,
			l_Pos.position.z - p_Operation.killZoneCenter.z
		)
		local s_Len = math.sqrt(s_WithdrawDir.x^2 + s_WithdrawDir.z^2)
		if s_Len > 0 then
			s_WithdrawDir = Vec3(s_WithdrawDir.x / s_Len, 0, s_WithdrawDir.z / s_Len)
		end

		l_Pos.bot.m_WithdrawDirection = s_WithdrawDir
	end

	m_Logger:Write("Withdrawal initiated")
end

-- =============================================
-- Update Logic
-- =============================================

---Main update
---@param p_DeltaTime number
function AmbushSystem:OnUpdate(p_DeltaTime)
	local s_ToRemove = {}

	for l_Key, l_Operation in pairs(self.m_Ambushes) do
		self:UpdateAmbush(l_Operation, p_DeltaTime)

		-- Check for completion
		if l_Operation.phase == AmbushPhase.Withdrawal then
			local s_Elapsed = (SharedUtils:GetTimeMS() - l_Operation.phaseStartTime) / 1000
			if s_Elapsed >= 10 then -- 10 seconds to complete withdrawal
				s_ToRemove[#s_ToRemove + 1] = l_Key
			end
		end
	end

	-- Remove completed ambushes
	for _, l_Key in ipairs(s_ToRemove) do
		self:EndAmbush(l_Key)
	end
end

---Update a single ambush operation
---@param p_Operation AmbushOperation
---@param p_DeltaTime number
function AmbushSystem:UpdateAmbush(p_Operation, p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_PhaseElapsed = (s_CurrentTime - p_Operation.phaseStartTime) / 1000

	-- Update targets in kill zone
	p_Operation.targetsInKillZone = self:GetTargetsInKillZone(p_Operation)

	if p_Operation.phase == AmbushPhase.Setup then
		if self:AllInPosition(p_Operation) then
			p_Operation.phase = AmbushPhase.Ready
			p_Operation.phaseStartTime = s_CurrentTime
			m_Logger:Write("Ambush ready - waiting for targets")

			for _, l_Pos in ipairs(p_Operation.positions) do
				l_Pos.bot.m_TacticalTask = "ambush_ready"
			end
		end

	elseif p_Operation.phase == AmbushPhase.Ready then
		-- Check for trigger conditions
		if #p_Operation.targetsInKillZone > 0 then
			-- Check trigger bot sees targets
			local s_ShouldTrigger = false

			for _, l_Pos in ipairs(p_Operation.positions) do
				if l_Pos.role == "initiator" then
					-- Simple check: any target within trigger distance
					if l_Pos.bot.m_Player and l_Pos.bot.m_Player.soldier then
						local s_BotPos = l_Pos.bot.m_Player.soldier.worldTransform.trans
						for _, l_Target in ipairs(p_Operation.targetsInKillZone) do
							if l_Target.soldier then
								local s_Distance = s_BotPos:Distance(l_Target.soldier.worldTransform.trans)
								if s_Distance <= AMBUSH_CONFIG.TriggerDistance then
									s_ShouldTrigger = true
									break
								end
							end
						end
					end
					break
				end
			end

			if s_ShouldTrigger then
				self:TriggerAmbush(p_Operation)
			end
		end

		-- Timeout waiting for ambush
		if s_PhaseElapsed >= AMBUSH_CONFIG.HoldFireTime * 10 then -- 100 seconds
			m_Logger:Write("Ambush timeout - aborting")
			self:StartWithdrawal(p_Operation)
		end

	elseif p_Operation.phase == AmbushPhase.Triggered then
		-- Initial burst phase
		if s_PhaseElapsed >= AMBUSH_CONFIG.InitialBurstTime then
			-- Check if targets remaining
			if #p_Operation.targetsInKillZone > 0 then
				self:StartExploitation(p_Operation)
			else
				-- All targets down, withdraw
				self:StartWithdrawal(p_Operation)
			end
		end

	elseif p_Operation.phase == AmbushPhase.Exploitation then
		-- Check exploitation completion
		if #p_Operation.targetsInKillZone == 0 or s_PhaseElapsed >= AMBUSH_CONFIG.WithdrawalDelay then
			self:StartWithdrawal(p_Operation)
		end
	end
end

---End an ambush operation
---@param p_Key string
function AmbushSystem:EndAmbush(p_Key)
	local s_Operation = self.m_Ambushes[p_Key]
	if s_Operation then
		-- Reset bot states
		for _, l_Pos in ipairs(s_Operation.positions) do
			l_Pos.bot.m_AmbushPosition = nil
			l_Pos.bot.m_AmbushFacing = nil
			l_Pos.bot.m_TacticalTask = nil
			l_Pos.bot.m_ForcedTarget = nil
			l_Pos.bot.m_WithdrawDirection = nil
			l_Pos.bot.m_FallingBack = false
		end
	end

	self.m_Ambushes[p_Key] = nil
	m_Logger:Write("Ambush ended: " .. p_Key)
end

---Cancel an ambush
---@param p_TeamId integer
---@param p_SquadId integer
function AmbushSystem:CancelAmbush(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	self:EndAmbush(s_Key)
end

---Check if squad is in an ambush
---@param p_TeamId integer
---@param p_SquadId integer
---@return boolean
function AmbushSystem:IsInAmbush(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	return self.m_Ambushes[s_Key] ~= nil
end

-- =============================================
-- Enemy Movement Tracking
-- =============================================

---Track enemy movement for route learning
---@param p_Player Player
---@param p_Position Vec3
function AmbushSystem:OnEnemyMovement(p_Player, p_Position)
	-- Future: learn patrol routes for better ambush planning
end

-- =============================================
-- Utility Functions
-- =============================================

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function AmbushSystem:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Get bots in squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function AmbushSystem:GetSquadBots(p_TeamId, p_SquadId)
	local s_Success, s_Utilities = pcall(function()
		return require('Shared/Utilities')
	end)

	if s_Success and s_Utilities then
		return s_Utilities:GetBotsInSquad(p_TeamId, p_SquadId)
	end

	return {}
end

-- Singleton
if g_AmbushSystem == nil then
	---@type AmbushSystem
	g_AmbushSystem = AmbushSystem()
end

return g_AmbushSystem
