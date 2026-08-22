---@class BoundingOverwatch
---@overload fun():BoundingOverwatch
BoundingOverwatch = class('BoundingOverwatch')

---@type Logger
local m_Logger = Logger("BoundingOverwatch", true)

-- Bounding overwatch states
local BoundState = {
	Idle = "idle",
	Moving = "moving",         -- This element is moving
	Overwatching = "overwatching", -- This element is providing cover
	Waiting = "waiting",       -- Waiting for other element to set
	Transitioning = "transitioning" -- Switching roles
}

-- Configuration
local BOUND_CONFIG = {
	-- Movement distances
	BoundDistance = 25,            -- How far to bound forward
	MinBoundDistance = 10,         -- Minimum bound distance
	MaxBoundDistance = 40,         -- Maximum bound distance

	-- Timing
	SetupTime = 2.0,               -- Time to set up overwatch position
	MovementTimeout = 15.0,        -- Max time for a bound before forcing swap
	TransitionDelay = 1.0,         -- Delay between swapping roles

	-- Spacing
	ElementSpacing = 8.0,          -- Space between elements
	OverwatchAngle = 45,           -- Degrees of coverage arc

	-- Team composition
	MinElementSize = 2,            -- Minimum bots per element
	MaxElementSize = 4,            -- Maximum bots per element
}

function BoundingOverwatch:__init()
	self:RegisterVars()
end

function BoundingOverwatch:RegisterVars()
	-- Track active bounding overwatch maneuvers
	---@type table<string, BoundingManeuver>
	self.m_ActiveManeuvers = {}

	-- Track element assignments
	---@type table<string, ElementAssignment>
	self.m_ElementAssignments = {}
end

---@class BoundingManeuver
---@field squadKey string
---@field teamId integer
---@field squadId integer
---@field objective Vec3
---@field currentPhase string
---@field elementA BoundElement
---@field elementB BoundElement
---@field startTime number
---@field lastSwapTime number

---@class BoundElement
---@field bots string[]
---@field state string
---@field position Vec3|nil
---@field targetPosition Vec3|nil
---@field overwatchDirection Vec3|nil

---@class ElementAssignment
---@field element string -- "A" or "B"
---@field role string -- "mover" or "overwatcher"

-- =============================================
-- Maneuver Management
-- =============================================

---Start a bounding overwatch maneuver for a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_ObjectivePosition Vec3
function BoundingOverwatch:StartManeuver(p_TeamId, p_SquadId, p_ObjectivePosition)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)

	-- Get all bots in the squad
	local s_Bots = self:GetBotsInSquad(p_TeamId, p_SquadId)

	if #s_Bots < BOUND_CONFIG.MinElementSize * 2 then
		m_Logger:Write("Not enough bots for bounding overwatch: " .. #s_Bots)
		return false
	end

	-- Split into two elements
	local s_ElementA, s_ElementB = self:SplitIntoElements(s_Bots)

	-- Get current squad center position
	local s_StartPosition = self:GetSquadCenter(s_Bots)
	if not s_StartPosition then
		return false
	end

	-- Create maneuver
	self.m_ActiveManeuvers[s_SquadKey] = {
		squadKey = s_SquadKey,
		teamId = p_TeamId,
		squadId = p_SquadId,
		objective = p_ObjectivePosition,
		currentPhase = "initial",
		elementA = {
			bots = s_ElementA,
			state = BoundState.Overwatching, -- A starts overwatching
			position = s_StartPosition,
			targetPosition = nil,
			overwatchDirection = self:GetDirection(s_StartPosition, p_ObjectivePosition)
		},
		elementB = {
			bots = s_ElementB,
			state = BoundState.Moving, -- B moves first
			position = s_StartPosition,
			targetPosition = self:CalculateBoundPosition(s_StartPosition, p_ObjectivePosition),
			overwatchDirection = nil
		},
		startTime = SharedUtils:GetTimeMS(),
		lastSwapTime = SharedUtils:GetTimeMS()
	}

	-- Assign bots to elements
	for _, l_BotName in ipairs(s_ElementA) do
		self.m_ElementAssignments[l_BotName] = {
			element = "A",
			role = "overwatcher"
		}
	end

	for _, l_BotName in ipairs(s_ElementB) do
		self.m_ElementAssignments[l_BotName] = {
			element = "B",
			role = "mover"
		}
	end

	-- Notify bots of their assignments
	self:AssignBotTasks(self.m_ActiveManeuvers[s_SquadKey])

	m_Logger:Write("Started bounding overwatch for squad " .. s_SquadKey ..
		" with " .. #s_ElementA .. "/" .. #s_ElementB .. " bots per element")

	return true
end

---Stop a bounding overwatch maneuver
---@param p_TeamId integer
---@param p_SquadId integer
function BoundingOverwatch:StopManeuver(p_TeamId, p_SquadId)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Maneuver = self.m_ActiveManeuvers[s_SquadKey]

	if not s_Maneuver then
		return
	end

	-- Clear element assignments
	for _, l_BotName in ipairs(s_Maneuver.elementA.bots) do
		self.m_ElementAssignments[l_BotName] = nil
	end

	for _, l_BotName in ipairs(s_Maneuver.elementB.bots) do
		self.m_ElementAssignments[l_BotName] = nil
	end

	self.m_ActiveManeuvers[s_SquadKey] = nil
	m_Logger:Write("Stopped bounding overwatch for squad " .. s_SquadKey)
end

---Check if a squad has an active bounding overwatch
---@param p_TeamId integer
---@param p_SquadId integer
---@return boolean
function BoundingOverwatch:HasActiveManeuver(p_TeamId, p_SquadId)
	local s_SquadKey = self:GetSquadKey(p_TeamId, p_SquadId)
	return self.m_ActiveManeuvers[s_SquadKey] ~= nil
end

-- =============================================
-- Update Logic
-- =============================================

---Main update function
---@param p_DeltaTime number
function BoundingOverwatch:OnUpdate(p_DeltaTime)
	for l_SquadKey, l_Maneuver in pairs(self.m_ActiveManeuvers) do
		self:UpdateManeuver(l_Maneuver, p_DeltaTime)
	end
end

---Update a single maneuver
---@param p_Maneuver BoundingManeuver
---@param p_DeltaTime number
function BoundingOverwatch:UpdateManeuver(p_Maneuver, p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Check if objective reached
	if self:IsObjectiveReached(p_Maneuver) then
		m_Logger:Write("Bounding overwatch reached objective for " .. p_Maneuver.squadKey)
		self:StopManeuver(p_Maneuver.teamId, p_Maneuver.squadId)
		return
	end

	-- Update element states
	self:UpdateElement(p_Maneuver, p_Maneuver.elementA, "A")
	self:UpdateElement(p_Maneuver, p_Maneuver.elementB, "B")

	-- Check for role swap
	local s_ElapsedSinceSwap = (s_CurrentTime - p_Maneuver.lastSwapTime) / 1000

	-- Swap if moving element has reached position or timeout
	local s_MovingElement = (p_Maneuver.elementA.state == BoundState.Moving) and p_Maneuver.elementA or p_Maneuver.elementB
	local s_OverwatchingElement = (p_Maneuver.elementA.state == BoundState.Overwatching) and p_Maneuver.elementA or p_Maneuver.elementB

	if s_MovingElement.state == BoundState.Moving then
		local s_ReachedPosition = self:HasElementReachedPosition(s_MovingElement)
		local s_Timeout = s_ElapsedSinceSwap >= BOUND_CONFIG.MovementTimeout

		if s_ReachedPosition or s_Timeout then
			self:SwapRoles(p_Maneuver)
		end
	end
end

---Update a single element
---@param p_Maneuver BoundingManeuver
---@param p_Element BoundElement
---@param p_ElementName string
function BoundingOverwatch:UpdateElement(p_Maneuver, p_Element, p_ElementName)
	-- Get current element position (average of bot positions)
	p_Element.position = self:GetElementCenter(p_Element.bots)

	if p_Element.state == BoundState.Moving then
		-- Check if bots need updated movement targets
		self:UpdateMovingElement(p_Maneuver, p_Element)

	elseif p_Element.state == BoundState.Overwatching then
		-- Ensure bots are in overwatch positions
		self:UpdateOverwatchingElement(p_Maneuver, p_Element)

	elseif p_Element.state == BoundState.Transitioning then
		-- Check if transition is complete
		local s_CurrentTime = SharedUtils:GetTimeMS()
		-- Transition logic handled in SwapRoles
	end
end

---Update a moving element
---@param p_Maneuver BoundingManeuver
---@param p_Element BoundElement
function BoundingOverwatch:UpdateMovingElement(p_Maneuver, p_Element)
	-- Assign movement tasks to bots
	for l_Index, l_BotName in ipairs(p_Element.bots) do
		local s_Bot = self:GetBot(l_BotName)
		if s_Bot then
			-- Calculate individual bot target with slight offset
			local s_Offset = (l_Index - 1) * 2 -- 2m spacing
			local s_BotTarget = Vec3(
				p_Element.targetPosition.x + s_Offset,
				p_Element.targetPosition.y,
				p_Element.targetPosition.z
			)

			s_Bot.m_SquadTask = "bound_move"
			s_Bot.m_BoundTarget = s_BotTarget
			s_Bot.m_BoundingState = "moving"
		end
	end
end

---Update an overwatching element
---@param p_Maneuver BoundingManeuver
---@param p_Element BoundElement
function BoundingOverwatch:UpdateOverwatchingElement(p_Maneuver, p_Element)
	-- Assign overwatch tasks to bots
	for l_Index, l_BotName in ipairs(p_Element.bots) do
		local s_Bot = self:GetBot(l_BotName)
		if s_Bot then
			-- Calculate overwatch arc for this bot
			local s_AngleOffset = ((l_Index - 1) / math.max(1, #p_Element.bots - 1) - 0.5) * BOUND_CONFIG.OverwatchAngle

			s_Bot.m_SquadTask = "bound_overwatch"
			s_Bot.m_OverwatchDirection = p_Element.overwatchDirection
			s_Bot.m_OverwatchAngleOffset = s_AngleOffset
			s_Bot.m_BoundingState = "overwatching"
			s_Bot._Shoot = true -- Ready to engage
		end
	end
end

---Swap roles between elements
---@param p_Maneuver BoundingManeuver
function BoundingOverwatch:SwapRoles(p_Maneuver)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Determine which element was moving
	local s_WasMoving = (p_Maneuver.elementA.state == BoundState.Moving) and "A" or "B"

	-- The element that was moving now overwatches
	-- The element that was overwatching now moves

	if s_WasMoving == "A" then
		-- A was moving, now overwatches
		p_Maneuver.elementA.state = BoundState.Overwatching
		p_Maneuver.elementA.overwatchDirection = self:GetDirection(
			p_Maneuver.elementA.position or Vec3(0,0,0),
			p_Maneuver.objective
		)

		-- B now moves
		p_Maneuver.elementB.state = BoundState.Moving
		p_Maneuver.elementB.targetPosition = self:CalculateBoundPosition(
			p_Maneuver.elementA.position or p_Maneuver.elementB.position,
			p_Maneuver.objective
		)
		p_Maneuver.elementB.overwatchDirection = nil

		-- Update assignments
		for _, l_BotName in ipairs(p_Maneuver.elementA.bots) do
			self.m_ElementAssignments[l_BotName].role = "overwatcher"
		end
		for _, l_BotName in ipairs(p_Maneuver.elementB.bots) do
			self.m_ElementAssignments[l_BotName].role = "mover"
		end
	else
		-- B was moving, now overwatches
		p_Maneuver.elementB.state = BoundState.Overwatching
		p_Maneuver.elementB.overwatchDirection = self:GetDirection(
			p_Maneuver.elementB.position or Vec3(0,0,0),
			p_Maneuver.objective
		)

		-- A now moves
		p_Maneuver.elementA.state = BoundState.Moving
		p_Maneuver.elementA.targetPosition = self:CalculateBoundPosition(
			p_Maneuver.elementB.position or p_Maneuver.elementA.position,
			p_Maneuver.objective
		)
		p_Maneuver.elementA.overwatchDirection = nil

		-- Update assignments
		for _, l_BotName in ipairs(p_Maneuver.elementB.bots) do
			self.m_ElementAssignments[l_BotName].role = "overwatcher"
		end
		for _, l_BotName in ipairs(p_Maneuver.elementA.bots) do
			self.m_ElementAssignments[l_BotName].role = "mover"
		end
	end

	p_Maneuver.lastSwapTime = s_CurrentTime

	-- Reassign bot tasks
	self:AssignBotTasks(p_Maneuver)

	m_Logger:Write("Bounding overwatch swap: " .. s_WasMoving .. " now overwatching")
end

---Assign tasks to all bots in the maneuver
---@param p_Maneuver BoundingManeuver
function BoundingOverwatch:AssignBotTasks(p_Maneuver)
	self:UpdateMovingElement(p_Maneuver,
		p_Maneuver.elementA.state == BoundState.Moving and p_Maneuver.elementA or p_Maneuver.elementB)
	self:UpdateOverwatchingElement(p_Maneuver,
		p_Maneuver.elementA.state == BoundState.Overwatching and p_Maneuver.elementA or p_Maneuver.elementB)
end

-- =============================================
-- Helper Functions
-- =============================================

---Split bots into two elements
---@param p_Bots Bot[]
---@return string[], string[]
function BoundingOverwatch:SplitIntoElements(p_Bots)
	local s_ElementA = {}
	local s_ElementB = {}

	for l_Index, l_Bot in ipairs(p_Bots) do
		if l_Index % 2 == 1 then
			s_ElementA[#s_ElementA + 1] = l_Bot.m_Player.name
		else
			s_ElementB[#s_ElementB + 1] = l_Bot.m_Player.name
		end
	end

	return s_ElementA, s_ElementB
end

---Calculate bound position (next position to move to)
---@param p_CurrentPosition Vec3
---@param p_Objective Vec3
---@return Vec3
function BoundingOverwatch:CalculateBoundPosition(p_CurrentPosition, p_Objective)
	local s_Direction = self:GetDirection(p_CurrentPosition, p_Objective)
	local s_Distance = p_CurrentPosition:Distance(p_Objective)

	-- Don't bound past the objective
	local s_BoundDistance = math.min(BOUND_CONFIG.BoundDistance, s_Distance)
	s_BoundDistance = math.max(s_BoundDistance, BOUND_CONFIG.MinBoundDistance)

	return Vec3(
		p_CurrentPosition.x + s_Direction.x * s_BoundDistance,
		p_CurrentPosition.y,
		p_CurrentPosition.z + s_Direction.z * s_BoundDistance
	)
end

---Check if element has reached its target position
---@param p_Element BoundElement
---@return boolean
function BoundingOverwatch:HasElementReachedPosition(p_Element)
	if not p_Element.position or not p_Element.targetPosition then
		return false
	end

	local s_Distance = p_Element.position:Distance(p_Element.targetPosition)
	return s_Distance < 5.0 -- Within 5 meters
end

---Check if objective is reached
---@param p_Maneuver BoundingManeuver
---@return boolean
function BoundingOverwatch:IsObjectiveReached(p_Maneuver)
	local s_Position = p_Maneuver.elementA.position or p_Maneuver.elementB.position
	if not s_Position then
		return false
	end

	local s_Distance = s_Position:Distance(p_Maneuver.objective)
	return s_Distance < 10.0 -- Within 10 meters of objective
end

---Get direction vector from one position to another
---@param p_From Vec3
---@param p_To Vec3
---@return Vec3
function BoundingOverwatch:GetDirection(p_From, p_To)
	local dx = p_To.x - p_From.x
	local dy = p_To.y - p_From.y
	local dz = p_To.z - p_From.z
	local length = math.sqrt(dx * dx + dy * dy + dz * dz)

	if length < 0.001 then
		return Vec3(0, 0, 1)
	end

	return Vec3(dx / length, dy / length, dz / length)
end

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function BoundingOverwatch:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Get all bots in a squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function BoundingOverwatch:GetBotsInSquad(p_TeamId, p_SquadId)
	local s_Bots = {}

	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return s_Bots
	end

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

---Get a single bot by name
---@param p_BotName string
---@return Bot|nil
function BoundingOverwatch:GetBot(p_BotName)
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if s_Success and s_BotManager then
		return s_BotManager:GetBotByName(p_BotName)
	end

	return nil
end

---Get squad center position
---@param p_Bots Bot[]
---@return Vec3|nil
function BoundingOverwatch:GetSquadCenter(p_Bots)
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

---Get element center position
---@param p_BotNames string[]
---@return Vec3|nil
function BoundingOverwatch:GetElementCenter(p_BotNames)
	local s_TotalX, s_TotalY, s_TotalZ = 0, 0, 0
	local s_Count = 0

	for _, l_BotName in ipairs(p_BotNames) do
		local s_Bot = self:GetBot(l_BotName)
		if s_Bot and s_Bot.m_Player and s_Bot.m_Player.soldier then
			local s_Pos = s_Bot.m_Player.soldier.worldTransform.trans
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

---Get element assignment for a bot
---@param p_BotName string
---@return ElementAssignment|nil
function BoundingOverwatch:GetBotAssignment(p_BotName)
	return self.m_ElementAssignments[p_BotName]
end

-- Singleton
if g_BoundingOverwatch == nil then
	---@type BoundingOverwatch
	g_BoundingOverwatch = BoundingOverwatch()
end

return g_BoundingOverwatch
