---@class PatrolSystem
---@overload fun():PatrolSystem
PatrolSystem = class('PatrolSystem')

---@type Logger
local m_Logger = Logger("PatrolSystem", true)

-- Patrol types
local PatrolType = {
	Point = "point",             -- Patrol between fixed points
	Area = "area",               -- Patrol within an area
	Perimeter = "perimeter",     -- Patrol around perimeter
	Random = "random",           -- Random movement within bounds
	Route = "route",             -- Follow specific route
}

-- Patrol behaviors
local PatrolBehavior = {
	Relaxed = "relaxed",         -- Casual movement, low alertness
	Alert = "alert",             -- Higher alertness, weapons ready
	Combat = "combat",           -- Combat patrol, full security
	Stealth = "stealth",         -- Quiet movement, avoid contact
}

-- Formation types for patrol
local PatrolFormation = {
	File = "file",               -- Single file
	Wedge = "wedge",             -- V formation
	Line = "line",               -- Side by side
	Staggered = "staggered",     -- Staggered column
	Diamond = "diamond",         -- Diamond formation
}

-- Configuration
local PATROL_CONFIG = {
	PointHoldTime = 5.0,         -- Seconds to hold at waypoint
	AreaSearchTime = 30.0,       -- Seconds to search an area
	SpacingRelaxed = 5.0,        -- Meters between patrol members
	SpacingAlert = 3.0,          -- Closer when alert
	SpacingCombat = 8.0,         -- Spread out in combat
	ScanAngle = 90,              -- Degrees to scan at waypoints
	ScanTime = 2.0,              -- Seconds per scan
	SpeedRelaxed = 2.0,          -- Walk speed
	SpeedAlert = 3.0,            -- Jog speed
	SpeedCombat = 4.0,           -- Run speed
}

function PatrolSystem:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("PatrolSystem initialized")
end

function PatrolSystem:RegisterVars()
	-- Active patrols
	---@type table<string, PatrolOperation>
	self.m_Patrols = {}

	-- Patrol routes (can be shared)
	---@type table<string, PatrolRoute>
	self.m_Routes = {}
end

---@class PatrolOperation
---@field id string
---@field squadKey string
---@field teamId integer
---@field squadId integer
---@field type string Patrol type
---@field behavior string Current behavior
---@field formation string Formation type
---@field waypoints Vec3[]
---@field currentWaypointIndex integer
---@field areaCenter Vec3|nil For area patrols
---@field areaRadius number For area patrols
---@field isReversing boolean For point patrols
---@field assignments PatrolAssignment[]
---@field state string moving, holding, scanning, searching
---@field stateStartTime number
---@field lastUpdateTime number

---@class PatrolAssignment
---@field bot Bot
---@field formationOffset Vec3
---@field role string point, flank_left, flank_right, rear, center
---@field isScanning boolean

---@class PatrolRoute
---@field name string
---@field waypoints Vec3[]
---@field isLoop boolean

function PatrolSystem:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('RMFunBots:EnemyContact', self, self.OnEnemyContact)
end

-- =============================================
-- Patrol Creation
-- =============================================

---Start a patrol
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Type string Patrol type
---@param p_Waypoints Vec3[]|nil Waypoints for point/route patrol
---@param p_AreaCenter Vec3|nil Center for area patrol
---@param p_AreaRadius number|nil Radius for area patrol
---@param p_Behavior string|nil Initial behavior
---@return boolean
function PatrolSystem:StartPatrol(p_TeamId, p_SquadId, p_Type, p_Waypoints, p_AreaCenter, p_AreaRadius, p_Behavior)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	if #s_Bots == 0 then
		m_Logger:Write("No bots available for patrol")
		return false
	end

	-- Validate inputs based on type
	if p_Type == PatrolType.Point or p_Type == PatrolType.Route then
		if not p_Waypoints or #p_Waypoints < 2 then
			m_Logger:Write("Point/Route patrol requires at least 2 waypoints")
			return false
		end
	elseif p_Type == PatrolType.Area or p_Type == PatrolType.Perimeter then
		if not p_AreaCenter then
			m_Logger:Write("Area/Perimeter patrol requires area center")
			return false
		end
	end

	local s_Behavior = p_Behavior or PatrolBehavior.Alert
	local s_Formation = self:SelectFormation(#s_Bots, s_Behavior)

	-- Create operation
	local s_Operation = {
		id = s_Key .. "_" .. tostring(SharedUtils:GetTimeMS()),
		squadKey = s_Key,
		teamId = p_TeamId,
		squadId = p_SquadId,
		type = p_Type,
		behavior = s_Behavior,
		formation = s_Formation,
		waypoints = p_Waypoints or {},
		currentWaypointIndex = 1,
		areaCenter = p_AreaCenter,
		areaRadius = p_AreaRadius or 50,
		isReversing = false,
		assignments = {},
		state = "moving",
		stateStartTime = SharedUtils:GetTimeMS(),
		lastUpdateTime = SharedUtils:GetTimeMS(),
	}

	-- Generate waypoints for area patrols
	if p_Type == PatrolType.Area then
		s_Operation.waypoints = self:GenerateAreaWaypoints(p_AreaCenter, p_AreaRadius)
	elseif p_Type == PatrolType.Perimeter then
		s_Operation.waypoints = self:GeneratePerimeterWaypoints(p_AreaCenter, p_AreaRadius)
	elseif p_Type == PatrolType.Random then
		s_Operation.waypoints = { p_AreaCenter }
	end

	-- Assign formation positions
	self:AssignFormationPositions(s_Operation, s_Bots)

	self.m_Patrols[s_Key] = s_Operation

	m_Logger:Write("Patrol started: " .. p_Type .. " (" .. s_Behavior .. ") with " .. #s_Bots .. " bots")
	return true
end

---Select formation based on conditions
---@param p_BotCount integer
---@param p_Behavior string
---@return string
function PatrolSystem:SelectFormation(p_BotCount, p_Behavior)
	if p_Behavior == PatrolBehavior.Stealth then
		return PatrolFormation.File
	elseif p_Behavior == PatrolBehavior.Combat then
		return p_BotCount >= 4 and PatrolFormation.Diamond or PatrolFormation.Wedge
	elseif p_BotCount >= 4 then
		return PatrolFormation.Staggered
	else
		return PatrolFormation.Wedge
	end
end

---Assign formation positions
---@param p_Operation PatrolOperation
---@param p_Bots Bot[]
function PatrolSystem:AssignFormationPositions(p_Operation, p_Bots)
	local s_Spacing = PATROL_CONFIG.SpacingAlert

	if p_Operation.behavior == PatrolBehavior.Relaxed then
		s_Spacing = PATROL_CONFIG.SpacingRelaxed
	elseif p_Operation.behavior == PatrolBehavior.Combat then
		s_Spacing = PATROL_CONFIG.SpacingCombat
	end

	if p_Operation.formation == PatrolFormation.File then
		self:AssignFileFormation(p_Operation, p_Bots, s_Spacing)
	elseif p_Operation.formation == PatrolFormation.Wedge then
		self:AssignWedgeFormation(p_Operation, p_Bots, s_Spacing)
	elseif p_Operation.formation == PatrolFormation.Line then
		self:AssignLineFormation(p_Operation, p_Bots, s_Spacing)
	elseif p_Operation.formation == PatrolFormation.Staggered then
		self:AssignStaggeredFormation(p_Operation, p_Bots, s_Spacing)
	elseif p_Operation.formation == PatrolFormation.Diamond then
		self:AssignDiamondFormation(p_Operation, p_Bots, s_Spacing)
	end
end

---File formation (single line)
---@param p_Operation PatrolOperation
---@param p_Bots Bot[]
---@param p_Spacing number
function PatrolSystem:AssignFileFormation(p_Operation, p_Bots, p_Spacing)
	for i, l_Bot in ipairs(p_Bots) do
		local s_Role = "center"
		if i == 1 then s_Role = "point"
		elseif i == #p_Bots then s_Role = "rear" end

		p_Operation.assignments[#p_Operation.assignments + 1] = {
			bot = l_Bot,
			formationOffset = Vec3(0, 0, -(i - 1) * p_Spacing),
			role = s_Role,
			isScanning = false,
		}
	end
end

---Wedge formation (V shape)
---@param p_Operation PatrolOperation
---@param p_Bots Bot[]
---@param p_Spacing number
function PatrolSystem:AssignWedgeFormation(p_Operation, p_Bots, p_Spacing)
	for i, l_Bot in ipairs(p_Bots) do
		local s_Role = "center"
		local s_Offset = Vec3(0, 0, 0)

		if i == 1 then
			s_Role = "point"
			s_Offset = Vec3(0, 0, 0)
		else
			local s_Row = math.ceil((i - 1) / 2)
			local s_Side = ((i - 1) % 2 == 0) and 1 or -1
			s_Offset = Vec3(s_Side * s_Row * p_Spacing * 0.7, 0, -s_Row * p_Spacing)
			s_Role = s_Side == 1 and "flank_right" or "flank_left"
		end

		p_Operation.assignments[#p_Operation.assignments + 1] = {
			bot = l_Bot,
			formationOffset = s_Offset,
			role = s_Role,
			isScanning = false,
		}
	end
end

---Line formation (side by side)
---@param p_Operation PatrolOperation
---@param p_Bots Bot[]
---@param p_Spacing number
function PatrolSystem:AssignLineFormation(p_Operation, p_Bots, p_Spacing)
	local s_TotalWidth = (#p_Bots - 1) * p_Spacing
	local s_StartX = -s_TotalWidth / 2

	for i, l_Bot in ipairs(p_Bots) do
		local s_Role = "center"
		if i == 1 then s_Role = "flank_left"
		elseif i == #p_Bots then s_Role = "flank_right" end

		p_Operation.assignments[#p_Operation.assignments + 1] = {
			bot = l_Bot,
			formationOffset = Vec3(s_StartX + (i - 1) * p_Spacing, 0, 0),
			role = s_Role,
			isScanning = false,
		}
	end
end

---Staggered column formation
---@param p_Operation PatrolOperation
---@param p_Bots Bot[]
---@param p_Spacing number
function PatrolSystem:AssignStaggeredFormation(p_Operation, p_Bots, p_Spacing)
	for i, l_Bot in ipairs(p_Bots) do
		local s_Role = "center"
		local s_Side = (i % 2 == 0) and 1 or -1
		local s_Row = math.ceil(i / 2) - 1

		if i == 1 then s_Role = "point"
		elseif i == #p_Bots then s_Role = "rear"
		elseif s_Side == 1 then s_Role = "flank_right"
		else s_Role = "flank_left" end

		p_Operation.assignments[#p_Operation.assignments + 1] = {
			bot = l_Bot,
			formationOffset = Vec3(s_Side * p_Spacing * 0.5, 0, -s_Row * p_Spacing),
			role = s_Role,
			isScanning = false,
		}
	end
end

---Diamond formation
---@param p_Operation PatrolOperation
---@param p_Bots Bot[]
---@param p_Spacing number
function PatrolSystem:AssignDiamondFormation(p_Operation, p_Bots, p_Spacing)
	local s_Positions = {
		{ Vec3(0, 0, 0), "point" },                            -- Front
		{ Vec3(-p_Spacing, 0, -p_Spacing), "flank_left" },     -- Left
		{ Vec3(p_Spacing, 0, -p_Spacing), "flank_right" },     -- Right
		{ Vec3(0, 0, -p_Spacing * 2), "rear" },                -- Rear
	}

	for i, l_Bot in ipairs(p_Bots) do
		local s_PosIndex = ((i - 1) % #s_Positions) + 1
		local s_Row = math.floor((i - 1) / #s_Positions)

		p_Operation.assignments[#p_Operation.assignments + 1] = {
			bot = l_Bot,
			formationOffset = Vec3(
				s_Positions[s_PosIndex][1].x,
				s_Positions[s_PosIndex][1].y,
				s_Positions[s_PosIndex][1].z - s_Row * p_Spacing * 2
			),
			role = s_Positions[s_PosIndex][2],
			isScanning = false,
		}
	end
end

-- =============================================
-- Waypoint Generation
-- =============================================

---Generate waypoints for area patrol
---@param p_Center Vec3
---@param p_Radius number
---@return Vec3[]
function PatrolSystem:GenerateAreaWaypoints(p_Center, p_Radius)
	local s_Waypoints = {}
	local s_GridSize = p_Radius / 3

	-- Create a grid pattern
	for x = -1, 1 do
		for z = -1, 1 do
			s_Waypoints[#s_Waypoints + 1] = Vec3(
				p_Center.x + x * s_GridSize,
				p_Center.y,
				p_Center.z + z * s_GridSize
			)
		end
	end

	-- Shuffle for variety
	for i = #s_Waypoints, 2, -1 do
		local j = math.random(1, i)
		s_Waypoints[i], s_Waypoints[j] = s_Waypoints[j], s_Waypoints[i]
	end

	return s_Waypoints
end

---Generate waypoints for perimeter patrol
---@param p_Center Vec3
---@param p_Radius number
---@return Vec3[]
function PatrolSystem:GeneratePerimeterWaypoints(p_Center, p_Radius)
	local s_Waypoints = {}
	local s_Points = 8 -- Octagon

	for i = 0, s_Points - 1 do
		local s_Angle = (i / s_Points) * math.pi * 2
		s_Waypoints[#s_Waypoints + 1] = Vec3(
			p_Center.x + math.cos(s_Angle) * p_Radius,
			p_Center.y,
			p_Center.z + math.sin(s_Angle) * p_Radius
		)
	end

	return s_Waypoints
end

-- =============================================
-- Patrol Update
-- =============================================

---Main update
---@param p_DeltaTime number
function PatrolSystem:OnUpdate(p_DeltaTime)
	for l_Key, l_Operation in pairs(self.m_Patrols) do
		self:UpdatePatrol(l_Operation, p_DeltaTime)
	end
end

---Update a single patrol
---@param p_Operation PatrolOperation
---@param p_DeltaTime number
function PatrolSystem:UpdatePatrol(p_Operation, p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()
	local s_StateElapsed = (s_CurrentTime - p_Operation.stateStartTime) / 1000

	-- Get current target waypoint
	local s_TargetWaypoint = p_Operation.waypoints[p_Operation.currentWaypointIndex]
	if not s_TargetWaypoint then
		return
	end

	-- Get point man position (formation reference)
	local s_PointMan = nil
	local s_PointManPos = nil
	for _, l_Assignment in ipairs(p_Operation.assignments) do
		if l_Assignment.role == "point" then
			s_PointMan = l_Assignment.bot
			if s_PointMan.m_Player and s_PointMan.m_Player.soldier then
				s_PointManPos = s_PointMan.m_Player.soldier.worldTransform.trans
			end
			break
		end
	end

	if not s_PointManPos then
		return
	end

	-- Calculate direction to waypoint
	local s_DirToWaypoint = Vec3(
		s_TargetWaypoint.x - s_PointManPos.x,
		0,
		s_TargetWaypoint.z - s_PointManPos.z
	)
	local s_DistToWaypoint = math.sqrt(s_DirToWaypoint.x^2 + s_DirToWaypoint.z^2)

	if s_DistToWaypoint > 0.1 then
		s_DirToWaypoint = Vec3(
			s_DirToWaypoint.x / s_DistToWaypoint,
			0,
			s_DirToWaypoint.z / s_DistToWaypoint
		)
	else
		s_DirToWaypoint = Vec3(0, 0, 1)
	end

	if p_Operation.state == "moving" then
		-- Update formation positions
		self:UpdateFormationPositions(p_Operation, s_TargetWaypoint, s_DirToWaypoint)

		-- Check if reached waypoint
		if s_DistToWaypoint <= 3 then
			p_Operation.state = "holding"
			p_Operation.stateStartTime = s_CurrentTime
		end

	elseif p_Operation.state == "holding" then
		-- Hold at waypoint briefly
		if s_StateElapsed >= PATROL_CONFIG.PointHoldTime then
			-- Start scanning
			p_Operation.state = "scanning"
			p_Operation.stateStartTime = s_CurrentTime
			self:StartScanning(p_Operation)
		end

	elseif p_Operation.state == "scanning" then
		-- Scan the area
		if s_StateElapsed >= PATROL_CONFIG.ScanTime * 2 then
			-- Move to next waypoint
			self:AdvanceToNextWaypoint(p_Operation)
			p_Operation.state = "moving"
			p_Operation.stateStartTime = s_CurrentTime
			self:StopScanning(p_Operation)
		end

	elseif p_Operation.state == "searching" then
		-- Area search behavior
		if s_StateElapsed >= PATROL_CONFIG.AreaSearchTime then
			p_Operation.state = "moving"
			p_Operation.stateStartTime = s_CurrentTime
		end
	end

	p_Operation.lastUpdateTime = s_CurrentTime
end

---Update formation positions
---@param p_Operation PatrolOperation
---@param p_Target Vec3
---@param p_Direction Vec3
function PatrolSystem:UpdateFormationPositions(p_Operation, p_Target, p_Direction)
	local s_Right = Vec3(-p_Direction.z, 0, p_Direction.x)
	local s_Speed = PATROL_CONFIG.SpeedAlert

	if p_Operation.behavior == PatrolBehavior.Relaxed then
		s_Speed = PATROL_CONFIG.SpeedRelaxed
	elseif p_Operation.behavior == PatrolBehavior.Combat then
		s_Speed = PATROL_CONFIG.SpeedCombat
	end

	for _, l_Assignment in ipairs(p_Operation.assignments) do
		-- Calculate world position from formation offset
		local s_WorldPos = Vec3(
			p_Target.x + s_Right.x * l_Assignment.formationOffset.x +
				p_Direction.x * l_Assignment.formationOffset.z,
			p_Target.y,
			p_Target.z + s_Right.z * l_Assignment.formationOffset.x +
				p_Direction.z * l_Assignment.formationOffset.z
		)

		-- Set bot movement
		l_Assignment.bot.m_PatrolTarget = s_WorldPos
		l_Assignment.bot.m_PatrolSpeed = s_Speed
		l_Assignment.bot.m_TacticalTask = "patrol"

		-- Weapons ready based on behavior
		l_Assignment.bot._Shoot = p_Operation.behavior ~= PatrolBehavior.Relaxed
	end
end

---Start scanning at waypoint
---@param p_Operation PatrolOperation
function PatrolSystem:StartScanning(p_Operation)
	for _, l_Assignment in ipairs(p_Operation.assignments) do
		l_Assignment.isScanning = true
		l_Assignment.bot.m_IsScanning = true

		-- Assign scan sectors based on role
		if l_Assignment.role == "point" then
			l_Assignment.bot.m_ScanSector = "front"
		elseif l_Assignment.role == "flank_left" then
			l_Assignment.bot.m_ScanSector = "left"
		elseif l_Assignment.role == "flank_right" then
			l_Assignment.bot.m_ScanSector = "right"
		elseif l_Assignment.role == "rear" then
			l_Assignment.bot.m_ScanSector = "rear"
		else
			l_Assignment.bot.m_ScanSector = "front"
		end
	end
end

---Stop scanning
---@param p_Operation PatrolOperation
function PatrolSystem:StopScanning(p_Operation)
	for _, l_Assignment in ipairs(p_Operation.assignments) do
		l_Assignment.isScanning = false
		l_Assignment.bot.m_IsScanning = false
		l_Assignment.bot.m_ScanSector = nil
	end
end

---Advance to next waypoint
---@param p_Operation PatrolOperation
function PatrolSystem:AdvanceToNextWaypoint(p_Operation)
	if p_Operation.type == PatrolType.Random then
		-- Generate random point in area
		if p_Operation.areaCenter then
			local s_Angle = math.random() * math.pi * 2
			local s_Radius = math.random() * p_Operation.areaRadius
			p_Operation.waypoints[1] = Vec3(
				p_Operation.areaCenter.x + math.cos(s_Angle) * s_Radius,
				p_Operation.areaCenter.y,
				p_Operation.areaCenter.z + math.sin(s_Angle) * s_Radius
			)
		end
		return
	end

	local s_NextIndex = p_Operation.currentWaypointIndex

	if p_Operation.isReversing then
		s_NextIndex = s_NextIndex - 1
		if s_NextIndex < 1 then
			s_NextIndex = 2
			p_Operation.isReversing = false
		end
	else
		s_NextIndex = s_NextIndex + 1
		if s_NextIndex > #p_Operation.waypoints then
			if p_Operation.type == PatrolType.Perimeter or p_Operation.type == PatrolType.Area then
				-- Loop
				s_NextIndex = 1
			else
				-- Reverse
				s_NextIndex = #p_Operation.waypoints - 1
				p_Operation.isReversing = true
			end
		end
	end

	p_Operation.currentWaypointIndex = s_NextIndex
end

-- =============================================
-- Behavior Changes
-- =============================================

---Change patrol behavior
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Behavior string
function PatrolSystem:SetBehavior(p_TeamId, p_SquadId, p_Behavior)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Operation = self.m_Patrols[s_Key]

	if not s_Operation then
		return
	end

	local s_OldBehavior = s_Operation.behavior
	s_Operation.behavior = p_Behavior

	if s_OldBehavior ~= p_Behavior then
		-- Update formation for new behavior
		s_Operation.formation = self:SelectFormation(#s_Operation.assignments, p_Behavior)
		local s_Bots = {}
		for _, l_Assignment in ipairs(s_Operation.assignments) do
			s_Bots[#s_Bots + 1] = l_Assignment.bot
		end
		s_Operation.assignments = {}
		self:AssignFormationPositions(s_Operation, s_Bots)

		m_Logger:Write("Patrol behavior changed: " .. s_OldBehavior .. " -> " .. p_Behavior)
	end
end

---Handle enemy contact
---@param p_TeamId integer
---@param p_SquadId integer
function PatrolSystem:OnEnemyContact(p_TeamId, p_SquadId)
	self:SetBehavior(p_TeamId, p_SquadId, PatrolBehavior.Combat)
end

---Stop patrol
---@param p_TeamId integer
---@param p_SquadId integer
function PatrolSystem:StopPatrol(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Operation = self.m_Patrols[s_Key]

	if s_Operation then
		-- Reset bot states
		for _, l_Assignment in ipairs(s_Operation.assignments) do
			l_Assignment.bot.m_PatrolTarget = nil
			l_Assignment.bot.m_PatrolSpeed = nil
			l_Assignment.bot.m_TacticalTask = nil
			l_Assignment.bot.m_IsScanning = false
			l_Assignment.bot.m_ScanSector = nil
		end

		self.m_Patrols[s_Key] = nil
		m_Logger:Write("Patrol stopped: " .. s_Key)
	end
end

---Check if squad is patrolling
---@param p_TeamId integer
---@param p_SquadId integer
---@return boolean
function PatrolSystem:IsPatrolling(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	return self.m_Patrols[s_Key] ~= nil
end

-- =============================================
-- Route Management
-- =============================================

---Create a named patrol route
---@param p_Name string
---@param p_Waypoints Vec3[]
---@param p_IsLoop boolean
function PatrolSystem:CreateRoute(p_Name, p_Waypoints, p_IsLoop)
	self.m_Routes[p_Name] = {
		name = p_Name,
		waypoints = p_Waypoints,
		isLoop = p_IsLoop or false,
	}
	m_Logger:Write("Route created: " .. p_Name .. " with " .. #p_Waypoints .. " waypoints")
end

---Start patrol on named route
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_RouteName string
---@param p_Behavior string|nil
---@return boolean
function PatrolSystem:StartRoutePatrol(p_TeamId, p_SquadId, p_RouteName, p_Behavior)
	local s_Route = self.m_Routes[p_RouteName]
	if not s_Route then
		m_Logger:Write("Route not found: " .. p_RouteName)
		return false
	end

	return self:StartPatrol(p_TeamId, p_SquadId, PatrolType.Route, s_Route.waypoints, nil, nil, p_Behavior)
end

-- =============================================
-- Utility Functions
-- =============================================

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function PatrolSystem:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Get bots in squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function PatrolSystem:GetSquadBots(p_TeamId, p_SquadId)
	local s_Success, s_Utilities = pcall(function()
		return require('Shared/Utilities')
	end)

	if s_Success and s_Utilities then
		return s_Utilities:GetBotsInSquad(p_TeamId, p_SquadId)
	end

	return {}
end

-- Singleton
if g_PatrolSystem == nil then
	---@type PatrolSystem
	g_PatrolSystem = PatrolSystem()
end

return g_PatrolSystem
