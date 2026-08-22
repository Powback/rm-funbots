---@class RoomClearing
---@overload fun():RoomClearing
RoomClearing = class('RoomClearing')

---@type Logger
local m_Logger = Logger("RoomClearing", true)

-- Room clearing techniques
local ClearingTechnique = {
	PointMan = "point_man",          -- Single point enters, others stack
	TwoMan = "two_man",              -- Two enter simultaneously
	Dynamic = "dynamic",             -- Full team dynamic entry
	Pieing = "pieing",               -- Slice the pie (gradual entry)
}

-- Stack positions
local StackPosition = {
	PointMan = 1,
	Number2 = 2,
	Number3 = 3,
	Number4 = 4,
	Rear = 5,
}

-- Clearing configuration
local CLEARING_CONFIG = {
	StackSpacing = 1.0,              -- Meters between stack members
	EntryDelay = 0.3,                -- Seconds between team members entering
	ClearingSpeed = 4.0,             -- Movement speed during clearing
	CornerCheckTime = 0.5,           -- Seconds to clear a corner
	RoomSweepTime = 2.0,             -- Seconds to clear a room
	DoorBreachTime = 0.5,            -- Seconds for door breach
}

function RoomClearing:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("RoomClearing initialized")
end

function RoomClearing:RegisterVars()
	-- Active clearing operations
	---@type table<string, ClearingOperation>
	self.m_Operations = {}

	-- Stack formations
	---@type table<string, StackFormation>
	self.m_Stacks = {}
end

---@class ClearingOperation
---@field squadKey string
---@field teamId integer
---@field squadId integer
---@field technique string
---@field phase string stack, breach, entry, clear, secure
---@field entryPoint Vec3
---@field entryDirection Vec3
---@field roomCenter Vec3
---@field roomSize Vec3
---@field startTime number
---@field lastPhaseTime number
---@field assignments table<string, ClearingAssignment>

---@class ClearingAssignment
---@field bot Bot
---@field position integer Stack position
---@field sector string Assigned clearing sector
---@field hasEntered boolean
---@field hasClearedSector boolean

---@class StackFormation
---@field position Vec3
---@field direction Vec3
---@field members Bot[]

function RoomClearing:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
end

-- =============================================
-- Clearing Operations
-- =============================================

---Start a room clearing operation
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_EntryPoint Vec3 Door/entry position
---@param p_EntryDirection Vec3 Direction into room
---@param p_RoomCenter Vec3|nil Optional room center
---@param p_Technique string|nil Clearing technique
function RoomClearing:StartClearing(p_TeamId, p_SquadId, p_EntryPoint, p_EntryDirection, p_RoomCenter, p_Technique)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	local s_Bots = self:GetSquadBots(p_TeamId, p_SquadId)

	if #s_Bots < 2 then
		m_Logger:Write("Not enough bots for room clearing")
		return false
	end

	local s_Technique = p_Technique or self:SelectTechnique(#s_Bots)

	-- Create operation
	local s_Operation = {
		squadKey = s_Key,
		teamId = p_TeamId,
		squadId = p_SquadId,
		technique = s_Technique,
		phase = "stack",
		entryPoint = p_EntryPoint,
		entryDirection = p_EntryDirection,
		roomCenter = p_RoomCenter or Vec3(
			p_EntryPoint.x + p_EntryDirection.x * 5,
			p_EntryPoint.y,
			p_EntryPoint.z + p_EntryDirection.z * 5
		),
		roomSize = Vec3(8, 3, 8), -- Default room size
		startTime = SharedUtils:GetTimeMS(),
		lastPhaseTime = SharedUtils:GetTimeMS(),
		assignments = {},
	}

	-- Assign bots to clearing positions
	self:AssignClearingRoles(s_Operation, s_Bots)

	self.m_Operations[s_Key] = s_Operation

	-- Start stacking
	self:FormStack(s_Operation)

	m_Logger:Write("Room clearing started: " .. s_Technique .. " with " .. #s_Bots .. " bots")
	return true
end

---Select appropriate technique based on team size
---@param p_BotCount integer
---@return string
function RoomClearing:SelectTechnique(p_BotCount)
	if p_BotCount >= 4 then
		return ClearingTechnique.Dynamic
	elseif p_BotCount >= 2 then
		return ClearingTechnique.TwoMan
	else
		return ClearingTechnique.PointMan
	end
end

---Assign clearing roles to bots
---@param p_Operation ClearingOperation
---@param p_Bots Bot[]
function RoomClearing:AssignClearingRoles(p_Operation, p_Bots)
	-- Sectors: front-left, front-right, back-left, back-right, center
	local s_Sectors = {"front_left", "front_right", "back_left", "back_right", "center"}

	for i, l_Bot in ipairs(p_Bots) do
		if l_Bot.m_Player then
			local s_Position = math.min(i, 5) -- Max 5 positions
			local s_Sector = s_Sectors[((i - 1) % #s_Sectors) + 1]

			p_Operation.assignments[l_Bot.m_Player.name] = {
				bot = l_Bot,
				position = s_Position,
				sector = s_Sector,
				hasEntered = false,
				hasClearedSector = false,
			}
		end
	end
end

---Form stack at entry point
---@param p_Operation ClearingOperation
function RoomClearing:FormStack(p_Operation)
	local s_StackDir = Vec3(
		-p_Operation.entryDirection.x,
		0,
		-p_Operation.entryDirection.z
	)

	-- Calculate perpendicular for side offset
	local s_SideDir = Vec3(-s_StackDir.z, 0, s_StackDir.x)

	-- Sort assignments by position
	local s_Sorted = {}
	for _, l_Assignment in pairs(p_Operation.assignments) do
		s_Sorted[#s_Sorted + 1] = l_Assignment
	end
	table.sort(s_Sorted, function(a, b) return a.position < b.position end)

	-- Position each bot in stack (alternating sides)
	for i, l_Assignment in ipairs(s_Sorted) do
		local s_StackOffset = (i - 1) * CLEARING_CONFIG.StackSpacing
		local s_SideOffset = (i % 2 == 0) and 0.5 or -0.5

		local s_StackPos = Vec3(
			p_Operation.entryPoint.x + s_StackDir.x * s_StackOffset + s_SideDir.x * s_SideOffset,
			p_Operation.entryPoint.y,
			p_Operation.entryPoint.z + s_StackDir.z * s_StackOffset + s_SideDir.z * s_SideOffset
		)

		-- Set bot movement target
		l_Assignment.bot.m_ClearingStackPos = s_StackPos
		l_Assignment.bot.m_ClearingState = "stacking"
		l_Assignment.bot.m_TacticalTask = "clearing"
	end

	m_Logger:Write("Stack formation initiated at entry point")
end

---Check if stack is formed
---@param p_Operation ClearingOperation
---@return boolean
function RoomClearing:IsStackFormed(p_Operation)
	for _, l_Assignment in pairs(p_Operation.assignments) do
		if l_Assignment.bot.m_Player and l_Assignment.bot.m_Player.soldier then
			local s_BotPos = l_Assignment.bot.m_Player.soldier.worldTransform.trans
			local s_TargetPos = l_Assignment.bot.m_ClearingStackPos

			if s_TargetPos then
				local s_Distance = s_BotPos:Distance(s_TargetPos)
				if s_Distance > 1.5 then
					return false
				end
			end
		end
	end
	return true
end

---Execute room entry
---@param p_Operation ClearingOperation
function RoomClearing:ExecuteEntry(p_Operation)
	p_Operation.phase = "entry"
	p_Operation.lastPhaseTime = SharedUtils:GetTimeMS()

	-- Sort by position for entry order
	local s_Sorted = {}
	for _, l_Assignment in pairs(p_Operation.assignments) do
		s_Sorted[#s_Sorted + 1] = l_Assignment
	end
	table.sort(s_Sorted, function(a, b) return a.position < b.position end)

	-- Calculate entry points based on technique
	if p_Operation.technique == ClearingTechnique.Dynamic then
		self:ExecuteDynamicEntry(p_Operation, s_Sorted)
	elseif p_Operation.technique == ClearingTechnique.TwoMan then
		self:ExecuteTwoManEntry(p_Operation, s_Sorted)
	else
		self:ExecutePointManEntry(p_Operation, s_Sorted)
	end

	m_Logger:Write("Entry execution started")
end

---Execute dynamic entry (all enter rapidly)
---@param p_Operation ClearingOperation
---@param p_Sorted ClearingAssignment[]
function RoomClearing:ExecuteDynamicEntry(p_Operation, p_Sorted)
	for i, l_Assignment in ipairs(p_Sorted) do
		-- Stagger entry slightly
		l_Assignment.bot.m_EntryDelay = (i - 1) * CLEARING_CONFIG.EntryDelay

		-- Calculate sector target position
		local s_SectorPos = self:GetSectorPosition(p_Operation, l_Assignment.sector)
		l_Assignment.bot.m_ClearingTarget = s_SectorPos
		l_Assignment.bot.m_ClearingState = "entering"
		l_Assignment.bot._Shoot = true
	end
end

---Execute two-man entry
---@param p_Operation ClearingOperation
---@param p_Sorted ClearingAssignment[]
function RoomClearing:ExecuteTwoManEntry(p_Operation, p_Sorted)
	-- First two enter together
	if #p_Sorted >= 1 then
		p_Sorted[1].bot.m_EntryDelay = 0
		p_Sorted[1].bot.m_ClearingTarget = self:GetSectorPosition(p_Operation, "front_left")
		p_Sorted[1].bot.m_ClearingState = "entering"
		p_Sorted[1].bot._Shoot = true
	end

	if #p_Sorted >= 2 then
		p_Sorted[2].bot.m_EntryDelay = 0
		p_Sorted[2].bot.m_ClearingTarget = self:GetSectorPosition(p_Operation, "front_right")
		p_Sorted[2].bot.m_ClearingState = "entering"
		p_Sorted[2].bot._Shoot = true
	end

	-- Others follow after delay
	for i = 3, #p_Sorted do
		p_Sorted[i].bot.m_EntryDelay = CLEARING_CONFIG.EntryDelay * 2
		p_Sorted[i].bot.m_ClearingTarget = self:GetSectorPosition(p_Operation, p_Sorted[i].sector)
		p_Sorted[i].bot.m_ClearingState = "entering"
		p_Sorted[i].bot._Shoot = true
	end
end

---Execute point man entry
---@param p_Operation ClearingOperation
---@param p_Sorted ClearingAssignment[]
function RoomClearing:ExecutePointManEntry(p_Operation, p_Sorted)
	-- Point man enters first
	if #p_Sorted >= 1 then
		p_Sorted[1].bot.m_EntryDelay = 0
		p_Sorted[1].bot.m_ClearingTarget = p_Operation.roomCenter
		p_Sorted[1].bot.m_ClearingState = "entering"
		p_Sorted[1].bot._Shoot = true
	end

	-- Others follow with delays
	for i = 2, #p_Sorted do
		p_Sorted[i].bot.m_EntryDelay = CLEARING_CONFIG.EntryDelay * i
		p_Sorted[i].bot.m_ClearingTarget = self:GetSectorPosition(p_Operation, p_Sorted[i].sector)
		p_Sorted[i].bot.m_ClearingState = "waiting"
	end
end

---Get position for a clearing sector
---@param p_Operation ClearingOperation
---@param p_Sector string
---@return Vec3
function RoomClearing:GetSectorPosition(p_Operation, p_Sector)
	local s_Center = p_Operation.roomCenter
	local s_Dir = p_Operation.entryDirection
	local s_Right = Vec3(-s_Dir.z, 0, s_Dir.x)
	local s_HalfWidth = p_Operation.roomSize.x / 2 - 1
	local s_HalfDepth = p_Operation.roomSize.z / 2 - 1

	if p_Sector == "front_left" then
		return Vec3(
			s_Center.x + s_Dir.x * s_HalfDepth - s_Right.x * s_HalfWidth,
			s_Center.y,
			s_Center.z + s_Dir.z * s_HalfDepth - s_Right.z * s_HalfWidth
		)
	elseif p_Sector == "front_right" then
		return Vec3(
			s_Center.x + s_Dir.x * s_HalfDepth + s_Right.x * s_HalfWidth,
			s_Center.y,
			s_Center.z + s_Dir.z * s_HalfDepth + s_Right.z * s_HalfWidth
		)
	elseif p_Sector == "back_left" then
		return Vec3(
			s_Center.x - s_Dir.x * s_HalfDepth - s_Right.x * s_HalfWidth,
			s_Center.y,
			s_Center.z - s_Dir.z * s_HalfDepth - s_Right.z * s_HalfWidth
		)
	elseif p_Sector == "back_right" then
		return Vec3(
			s_Center.x - s_Dir.x * s_HalfDepth + s_Right.x * s_HalfWidth,
			s_Center.y,
			s_Center.z - s_Dir.z * s_HalfDepth + s_Right.z * s_HalfWidth
		)
	else -- center
		return s_Center
	end
end

---Check if all bots have entered
---@param p_Operation ClearingOperation
---@return boolean
function RoomClearing:HaveAllEntered(p_Operation)
	for _, l_Assignment in pairs(p_Operation.assignments) do
		if not l_Assignment.hasEntered then
			-- Check if bot reached entry point
			if l_Assignment.bot.m_Player and l_Assignment.bot.m_Player.soldier then
				local s_BotPos = l_Assignment.bot.m_Player.soldier.worldTransform.trans
				local s_EntryPos = p_Operation.entryPoint

				-- Check if passed entry point (inside room)
				local s_ToBot = Vec3(
					s_BotPos.x - s_EntryPos.x,
					0,
					s_BotPos.z - s_EntryPos.z
				)
				local s_DotProduct = s_ToBot.x * p_Operation.entryDirection.x +
					s_ToBot.z * p_Operation.entryDirection.z

				if s_DotProduct > 1 then
					l_Assignment.hasEntered = true
				else
					return false
				end
			end
		end
	end
	return true
end

---Execute clearing phase
---@param p_Operation ClearingOperation
function RoomClearing:ExecuteClearing(p_Operation)
	p_Operation.phase = "clear"
	p_Operation.lastPhaseTime = SharedUtils:GetTimeMS()

	for _, l_Assignment in pairs(p_Operation.assignments) do
		l_Assignment.bot.m_ClearingState = "clearing"
		-- Bot should sweep sector
	end

	m_Logger:Write("Room clearing phase started")
end

---Check if room is cleared
---@param p_Operation ClearingOperation
---@return boolean
function RoomClearing:IsRoomCleared(p_Operation)
	local s_ElapsedTime = (SharedUtils:GetTimeMS() - p_Operation.lastPhaseTime) / 1000
	return s_ElapsedTime >= CLEARING_CONFIG.RoomSweepTime
end

---Secure the room
---@param p_Operation ClearingOperation
function RoomClearing:SecureRoom(p_Operation)
	p_Operation.phase = "secure"
	p_Operation.lastPhaseTime = SharedUtils:GetTimeMS()

	-- Bots take defensive positions
	for _, l_Assignment in pairs(p_Operation.assignments) do
		l_Assignment.bot.m_ClearingState = "secure"
		-- Position facing potential entry points
	end

	m_Logger:Write("Room secured")
end

-- =============================================
-- Update Logic
-- =============================================

---Main update
---@param p_DeltaTime number
function RoomClearing:OnUpdate(p_DeltaTime)
	local s_ToRemove = {}

	for l_Key, l_Operation in pairs(self.m_Operations) do
		self:UpdateOperation(l_Operation, p_DeltaTime)

		-- Check for completion
		if l_Operation.phase == "secure" then
			local s_ElapsedTime = (SharedUtils:GetTimeMS() - l_Operation.lastPhaseTime) / 1000
			if s_ElapsedTime >= 3.0 then
				s_ToRemove[#s_ToRemove + 1] = l_Key
			end
		end
	end

	-- Remove completed operations
	for _, l_Key in ipairs(s_ToRemove) do
		self:EndOperation(l_Key)
	end
end

---Update a single operation
---@param p_Operation ClearingOperation
---@param p_DeltaTime number
function RoomClearing:UpdateOperation(p_Operation, p_DeltaTime)
	if p_Operation.phase == "stack" then
		if self:IsStackFormed(p_Operation) then
			self:ExecuteEntry(p_Operation)
		end

	elseif p_Operation.phase == "entry" then
		-- Update entry delays and movement
		for _, l_Assignment in pairs(p_Operation.assignments) do
			if l_Assignment.bot.m_ClearingState == "waiting" then
				l_Assignment.bot.m_EntryDelay = l_Assignment.bot.m_EntryDelay - p_DeltaTime
				if l_Assignment.bot.m_EntryDelay <= 0 then
					l_Assignment.bot.m_ClearingState = "entering"
					l_Assignment.bot._Shoot = true
				end
			end
		end

		if self:HaveAllEntered(p_Operation) then
			self:ExecuteClearing(p_Operation)
		end

	elseif p_Operation.phase == "clear" then
		if self:IsRoomCleared(p_Operation) then
			self:SecureRoom(p_Operation)
		end
	end
end

---End a clearing operation
---@param p_Key string
function RoomClearing:EndOperation(p_Key)
	local s_Operation = self.m_Operations[p_Key]
	if s_Operation then
		-- Reset bot states
		for _, l_Assignment in pairs(s_Operation.assignments) do
			l_Assignment.bot.m_ClearingState = nil
			l_Assignment.bot.m_ClearingTarget = nil
			l_Assignment.bot.m_ClearingStackPos = nil
			l_Assignment.bot.m_TacticalTask = nil
		end
	end

	self.m_Operations[p_Key] = nil
	m_Logger:Write("Clearing operation ended: " .. p_Key)
end

---Cancel a clearing operation
---@param p_TeamId integer
---@param p_SquadId integer
function RoomClearing:CancelClearing(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	self:EndOperation(s_Key)
end

---Check if squad is in a clearing operation
---@param p_TeamId integer
---@param p_SquadId integer
---@return boolean
function RoomClearing:IsClearing(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)
	return self.m_Operations[s_Key] ~= nil
end

-- =============================================
-- Utility Functions
-- =============================================

---Get squad key
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function RoomClearing:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

---Get bots in squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function RoomClearing:GetSquadBots(p_TeamId, p_SquadId)
	local s_Success, s_Utilities = pcall(function()
		return require('Shared/Utilities')
	end)

	if s_Success and s_Utilities then
		return s_Utilities:GetBotsInSquad(p_TeamId, p_SquadId)
	end

	return {}
end

-- Singleton
if g_RoomClearing == nil then
	---@type RoomClearing
	g_RoomClearing = RoomClearing()
end

return g_RoomClearing
