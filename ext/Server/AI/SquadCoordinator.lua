---@class SquadCoordinator
---@overload fun():SquadCoordinator
SquadCoordinator = class('SquadCoordinator')

---@type Logger
local m_Logger = Logger("SquadCoordinator", true)

-- Formation types for squad movement
local FormationType = {
	Column = "column",       -- Single file, follow the leader
	Line = "line",           -- Spread out horizontally
	Wedge = "wedge",         -- V-formation
	Staggered = "staggered", -- Alternating sides
	Diamond = "diamond"      -- Diamond formation
}

-- Squad behavior modes
local SquadBehavior = {
	Idle = "idle",
	Moving = "moving",
	Attacking = "attacking",
	Defending = "defending",
	Observing = "observing",
	Regrouping = "regrouping"
}

-- Spacing constants
local FORMATION_SPACING = 5.0        -- Meters between bots in formation
local ATTACK_SPREAD = 8.0            -- Spread when attacking
local DEFEND_RADIUS = 15.0           -- Radius to hold when defending
local REGROUP_DISTANCE = 30.0        -- Distance before calling regroup
local OBJECTIVE_TOLERANCE = 10.0     -- Distance to consider "at objective"

function SquadCoordinator:__init()
	self:RegisterVars()
	self:RegisterEvents()
end

function SquadCoordinator:RegisterVars()
	---@type table<string, SquadState>
	self.m_SquadStates = {}
	self.m_UpdateTimer = 0
	self.m_UpdateInterval = 0.5 -- Update every 500ms
end

function SquadCoordinator:RegisterEvents()
	-- Listen for squad objective changes from SquadAdapter
	Events:Subscribe('RMFunBots:SquadObjectiveChanged', self, self.OnSquadObjectiveChanged)

	-- Listen for bot creation/destruction
	Events:Subscribe('Bot:Created', self, self.OnBotCreated)
	Events:Subscribe('Bot:Destroyed', self, self.OnBotDestroyed)
end

-- =============================================
-- Squad State Management
-- =============================================

---@class SquadState
---@field teamId integer
---@field squadId integer
---@field behavior string
---@field objective table|nil
---@field formation string
---@field members table<string, BotSquadMember>
---@field leader string|nil
---@field lastUpdate number

---@class BotSquadMember
---@field botName string
---@field role string
---@field formationOffset Vec3
---@field currentTask string

---Get or create squad state
---@param p_TeamId integer
---@param p_SquadId integer
---@return SquadState
function SquadCoordinator:GetSquadState(p_TeamId, p_SquadId)
	local s_Key = self:GetSquadKey(p_TeamId, p_SquadId)

	if not self.m_SquadStates[s_Key] then
		self.m_SquadStates[s_Key] = {
			teamId = p_TeamId,
			squadId = p_SquadId,
			behavior = SquadBehavior.Idle,
			objective = nil,
			formation = FormationType.Column,
			members = {},
			leader = nil,
			lastUpdate = 0
		}
	end

	return self.m_SquadStates[s_Key]
end

---Get squad key for indexing
---@param p_TeamId integer
---@param p_SquadId integer
---@return string
function SquadCoordinator:GetSquadKey(p_TeamId, p_SquadId)
	return tostring(p_TeamId) .. "_" .. tostring(p_SquadId)
end

-- =============================================
-- Event Handlers
-- =============================================

---Handle squad objective changes
---@param p_TeamId integer
---@param p_SquadId integer
---@param p_Objective table
function SquadCoordinator:OnSquadObjectiveChanged(p_TeamId, p_SquadId, p_Objective)
	local s_State = self:GetSquadState(p_TeamId, p_SquadId)
	s_State.objective = p_Objective

	-- Update behavior based on objective type
	if p_Objective.type == "attack" then
		s_State.behavior = SquadBehavior.Attacking
		s_State.formation = FormationType.Wedge
	elseif p_Objective.type == "defend" then
		s_State.behavior = SquadBehavior.Defending
		s_State.formation = FormationType.Diamond
	elseif p_Objective.type == "move" then
		s_State.behavior = SquadBehavior.Moving
		s_State.formation = FormationType.Column
	elseif p_Objective.type == "observe" then
		s_State.behavior = SquadBehavior.Observing
		s_State.formation = FormationType.Line
	else
		s_State.behavior = SquadBehavior.Moving
		s_State.formation = FormationType.Column
	end

	m_Logger:Write("Squad " .. tostring(p_SquadId) .. " behavior changed to: " .. s_State.behavior)

	-- Assign tasks to all squad members
	self:AssignSquadTasks(s_State)
end

---Handle bot created
---@param p_Bot Bot
function SquadCoordinator:OnBotCreated(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_TeamId = p_Bot.m_Player.teamId
	local s_SquadId = p_Bot.m_Player.squadId

	if s_SquadId == 0 or s_SquadId == nil then
		return
	end

	local s_State = self:GetSquadState(s_TeamId, s_SquadId)

	-- Add bot to squad members
	s_State.members[p_Bot.m_Player.name] = {
		botName = p_Bot.m_Player.name,
		role = self:AssignRole(s_State, p_Bot),
		formationOffset = Vec3(0, 0, 0),
		currentTask = "idle"
	}

	-- Assign formation position
	self:AssignFormationPositions(s_State)

	m_Logger:Write("Bot " .. p_Bot.m_Player.name .. " added to squad " .. tostring(s_SquadId))
end

---Handle bot destroyed
---@param p_Bot Bot
function SquadCoordinator:OnBotDestroyed(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_TeamId = p_Bot.m_Player.teamId
	local s_SquadId = p_Bot.m_Player.squadId

	if s_SquadId == 0 or s_SquadId == nil then
		return
	end

	local s_State = self:GetSquadState(s_TeamId, s_SquadId)
	s_State.members[p_Bot.m_Player.name] = nil

	-- Reassign formation positions
	self:AssignFormationPositions(s_State)
end

-- =============================================
-- Role Assignment
-- =============================================

---Assign a role to a bot based on squad needs
---@param p_State SquadState
---@param p_Bot Bot
---@return string Role name
function SquadCoordinator:AssignRole(p_State, p_Bot)
	-- Count existing roles
	local s_RoleCounts = {
		pointman = 0,
		flanker_left = 0,
		flanker_right = 0,
		support = 0,
		rear_guard = 0,
		medic = 0
	}

	for _, l_Member in pairs(p_State.members) do
		if s_RoleCounts[l_Member.role] then
			s_RoleCounts[l_Member.role] = s_RoleCounts[l_Member.role] + 1
		end
	end

	-- Get bot's kit to help determine role
	-- For now, assign roles based on what's needed
	if s_RoleCounts.pointman == 0 then
		return "pointman"
	elseif s_RoleCounts.flanker_left == 0 then
		return "flanker_left"
	elseif s_RoleCounts.flanker_right == 0 then
		return "flanker_right"
	elseif s_RoleCounts.support == 0 then
		return "support"
	elseif s_RoleCounts.medic == 0 then
		return "medic"
	else
		return "rear_guard"
	end
end

-- =============================================
-- Formation Management
-- =============================================

---Assign formation positions to all squad members
---@param p_State SquadState
function SquadCoordinator:AssignFormationPositions(p_State)
	local s_Index = 0

	for l_Name, l_Member in pairs(p_State.members) do
		l_Member.formationOffset = self:GetFormationOffset(p_State.formation, s_Index, l_Member.role)
		s_Index = s_Index + 1
	end
end

---Get formation offset for a specific position
---@param p_Formation string Formation type
---@param p_Index integer Position index in formation
---@param p_Role string Bot role
---@return Vec3 Offset from formation center
function SquadCoordinator:GetFormationOffset(p_Formation, p_Index, p_Role)
	local s_Spacing = FORMATION_SPACING

	if p_Formation == FormationType.Column then
		-- Single file
		return Vec3(0, 0, -s_Spacing * p_Index)

	elseif p_Formation == FormationType.Line then
		-- Spread out horizontally
		local s_HalfIndex = p_Index - 3 -- Center around middle
		return Vec3(s_HalfIndex * s_Spacing, 0, 0)

	elseif p_Formation == FormationType.Wedge then
		-- V-formation
		if p_Index == 0 then
			return Vec3(0, 0, 0) -- Point
		end
		local s_Row = math.ceil(p_Index / 2)
		local s_Side = (p_Index % 2 == 1) and -1 or 1
		return Vec3(s_Side * s_Row * s_Spacing, 0, -s_Row * s_Spacing)

	elseif p_Formation == FormationType.Staggered then
		-- Alternating sides
		local s_Side = (p_Index % 2 == 0) and -1 or 1
		local s_Row = math.floor(p_Index / 2)
		return Vec3(s_Side * s_Spacing, 0, -s_Row * s_Spacing)

	elseif p_Formation == FormationType.Diamond then
		-- Diamond for defense
		local s_Positions = {
			Vec3(0, 0, s_Spacing),       -- Front
			Vec3(-s_Spacing, 0, 0),      -- Left
			Vec3(s_Spacing, 0, 0),       -- Right
			Vec3(0, 0, -s_Spacing),      -- Back
			Vec3(-s_Spacing/2, 0, s_Spacing/2),  -- Front-left
			Vec3(s_Spacing/2, 0, s_Spacing/2),   -- Front-right
			Vec3(-s_Spacing/2, 0, -s_Spacing/2), -- Back-left
			Vec3(s_Spacing/2, 0, -s_Spacing/2)   -- Back-right
		}
		return s_Positions[(p_Index % #s_Positions) + 1] or Vec3(0, 0, 0)
	end

	return Vec3(0, 0, 0)
end

-- =============================================
-- Task Assignment
-- =============================================

---Assign tasks to all squad members based on objective
---@param p_State SquadState
function SquadCoordinator:AssignSquadTasks(p_State)
	if not p_State.objective then
		-- No objective, set everyone to idle
		for _, l_Member in pairs(p_State.members) do
			l_Member.currentTask = "idle"
		end
		return
	end

	local s_ObjectivePos = p_State.objective.position

	for l_Name, l_Member in pairs(p_State.members) do
		-- Assign task based on behavior and role
		if p_State.behavior == SquadBehavior.Attacking then
			l_Member.currentTask = self:GetAttackTask(l_Member.role, s_ObjectivePos)

		elseif p_State.behavior == SquadBehavior.Defending then
			l_Member.currentTask = self:GetDefendTask(l_Member.role, s_ObjectivePos)

		elseif p_State.behavior == SquadBehavior.Moving then
			l_Member.currentTask = "move_to_objective"

		elseif p_State.behavior == SquadBehavior.Observing then
			l_Member.currentTask = "observe"

		else
			l_Member.currentTask = "idle"
		end

		m_Logger:Write("Bot " .. l_Name .. " assigned task: " .. l_Member.currentTask)
	end

	-- Notify bots of their new tasks
	self:NotifyBotsOfTasks(p_State)
end

---Get attack task for a role
---@param p_Role string
---@param p_ObjectivePos Vec3
---@return string
function SquadCoordinator:GetAttackTask(p_Role, p_ObjectivePos)
	if p_Role == "pointman" then
		return "assault_front"
	elseif p_Role == "flanker_left" then
		return "flank_left"
	elseif p_Role == "flanker_right" then
		return "flank_right"
	elseif p_Role == "support" then
		return "suppress"
	elseif p_Role == "medic" then
		return "follow_support"
	else
		return "assault_rear"
	end
end

---Get defend task for a role
---@param p_Role string
---@param p_ObjectivePos Vec3
---@return string
function SquadCoordinator:GetDefendTask(p_Role, p_ObjectivePos)
	if p_Role == "pointman" then
		return "hold_front"
	elseif p_Role == "flanker_left" then
		return "watch_left"
	elseif p_Role == "flanker_right" then
		return "watch_right"
	elseif p_Role == "support" then
		return "cover_position"
	elseif p_Role == "medic" then
		return "stay_back"
	else
		return "watch_rear"
	end
end

---Notify bots of their assigned tasks
---@param p_State SquadState
function SquadCoordinator:NotifyBotsOfTasks(p_State)
	-- Get BotManager to access bots
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success or not s_BotManager then
		return
	end

	for l_Name, l_Member in pairs(p_State.members) do
		local s_Bot = s_BotManager:GetBotByName(l_Name)

		if s_Bot then
			-- Store task info on bot for state machine to use
			s_Bot.m_SquadTask = l_Member.currentTask
			s_Bot.m_SquadRole = l_Member.role
			s_Bot.m_FormationOffset = l_Member.formationOffset

			if p_State.objective then
				s_Bot.m_SquadObjective = {
					type = p_State.objective.type,
					position = p_State.objective.position
				}
			end
		end
	end
end

-- =============================================
-- Update Loop
-- =============================================

---Update all squad coordination (called from main update loop)
---@param p_DeltaTime number
function SquadCoordinator:OnUpdate(p_DeltaTime)
	self.m_UpdateTimer = self.m_UpdateTimer + p_DeltaTime

	if self.m_UpdateTimer < self.m_UpdateInterval then
		return
	end

	self.m_UpdateTimer = 0

	-- Update each squad
	for l_Key, l_State in pairs(self.m_SquadStates) do
		self:UpdateSquad(l_State)
	end
end

---Update a single squad
---@param p_State SquadState
function SquadCoordinator:UpdateSquad(p_State)
	-- Check if squad needs to regroup
	if self:ShouldRegroup(p_State) then
		self:CallRegroup(p_State)
		return
	end

	-- Check if squad has reached objective
	if p_State.objective and self:IsAtObjective(p_State) then
		self:OnObjectiveReached(p_State)
	end
end

---Check if squad should regroup (members too spread out)
---@param p_State SquadState
---@return boolean
function SquadCoordinator:ShouldRegroup(p_State)
	-- Get average position and check distances
	local s_Positions = {}
	local s_BotManager = nil

	local s_Success, s_Result = pcall(function()
		return require('BotManager')
	end)

	if s_Success then
		s_BotManager = s_Result
	else
		return false
	end

	for l_Name, _ in pairs(p_State.members) do
		local s_Bot = s_BotManager:GetBotByName(l_Name)
		if s_Bot and s_Bot.m_Player and s_Bot.m_Player.soldier then
			s_Positions[#s_Positions + 1] = s_Bot.m_Player.soldier.worldTransform.trans
		end
	end

	if #s_Positions < 2 then
		return false
	end

	-- Calculate max distance between any two members
	local s_MaxDistance = 0
	for i = 1, #s_Positions do
		for j = i + 1, #s_Positions do
			local s_Distance = s_Positions[i]:Distance(s_Positions[j])
			if s_Distance > s_MaxDistance then
				s_MaxDistance = s_Distance
			end
		end
	end

	return s_MaxDistance > REGROUP_DISTANCE
end

---Call for squad to regroup
---@param p_State SquadState
function SquadCoordinator:CallRegroup(p_State)
	p_State.behavior = SquadBehavior.Regrouping

	-- Set all bots to move toward squad center
	for l_Name, l_Member in pairs(p_State.members) do
		l_Member.currentTask = "regroup"
	end

	self:NotifyBotsOfTasks(p_State)
	m_Logger:Write("Squad " .. tostring(p_State.squadId) .. " regrouping")
end

---Check if squad has reached its objective
---@param p_State SquadState
---@return boolean
function SquadCoordinator:IsAtObjective(p_State)
	if not p_State.objective or not p_State.objective.position then
		return false
	end

	-- Check if any member is close enough to objective
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success then
		return false
	end

	for l_Name, _ in pairs(p_State.members) do
		local s_Bot = s_BotManager:GetBotByName(l_Name)
		if s_Bot and s_Bot.m_Player and s_Bot.m_Player.soldier then
			local s_Distance = s_Bot.m_Player.soldier.worldTransform.trans:Distance(p_State.objective.position)
			if s_Distance < OBJECTIVE_TOLERANCE then
				return true
			end
		end
	end

	return false
end

---Handle objective reached
---@param p_State SquadState
function SquadCoordinator:OnObjectiveReached(p_State)
	-- Transition to appropriate behavior
	if p_State.objective.type == "attack" then
		-- Stay in attack mode, engage enemies
		p_State.behavior = SquadBehavior.Attacking
	elseif p_State.objective.type == "defend" then
		-- Set up defensive positions
		p_State.behavior = SquadBehavior.Defending
		self:SetupDefensivePositions(p_State)
	elseif p_State.objective.type == "move" then
		-- Objective complete, wait for new orders
		p_State.behavior = SquadBehavior.Idle
	end

	m_Logger:Write("Squad " .. tostring(p_State.squadId) .. " reached objective, behavior: " .. p_State.behavior)
end

---Set up defensive positions around objective
---@param p_State SquadState
function SquadCoordinator:SetupDefensivePositions(p_State)
	if not p_State.objective then
		return
	end

	-- Assign defensive formation around the objective
	p_State.formation = FormationType.Diamond
	self:AssignFormationPositions(p_State)
	self:AssignSquadTasks(p_State)
end

-- =============================================
-- Utility Functions
-- =============================================

---Get the center position of a squad
---@param p_State SquadState
---@return Vec3|nil
function SquadCoordinator:GetSquadCenter(p_State)
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if not s_Success then
		return nil
	end

	local s_TotalX, s_TotalY, s_TotalZ = 0, 0, 0
	local s_Count = 0

	for l_Name, _ in pairs(p_State.members) do
		local s_Bot = s_BotManager:GetBotByName(l_Name)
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

---Calculate target position for a bot based on formation
---@param p_State SquadState
---@param p_BotName string
---@return Vec3|nil
function SquadCoordinator:GetBotTargetPosition(p_State, p_BotName)
	local s_Member = p_State.members[p_BotName]
	if not s_Member then
		return nil
	end

	-- Get the formation reference point (objective or squad center)
	local s_ReferencePos = nil

	if p_State.objective and p_State.objective.position then
		s_ReferencePos = p_State.objective.position
	else
		s_ReferencePos = self:GetSquadCenter(p_State)
	end

	if not s_ReferencePos then
		return nil
	end

	-- Apply formation offset
	return Vec3(
		s_ReferencePos.x + s_Member.formationOffset.x,
		s_ReferencePos.y + s_Member.formationOffset.y,
		s_ReferencePos.z + s_Member.formationOffset.z
	)
end

-- Singleton
if g_SquadCoordinator == nil then
	---@type SquadCoordinator
	g_SquadCoordinator = SquadCoordinator()
end

return g_SquadCoordinator
