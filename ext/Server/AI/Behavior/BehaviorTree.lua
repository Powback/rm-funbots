---@class BehaviorTree
---@overload fun():BehaviorTree
BehaviorTree = class('BehaviorTree')

-- Initialize static tables early (before functions that use them)
BehaviorTree.Conditions = {}
BehaviorTree.Actions = {}

---@type Logger
local m_Logger = Logger("BehaviorTree", true)

-- Node status
local NodeStatus = {
	Success = "success",
	Failure = "failure",
	Running = "running",
}

-- Node types
local NodeType = {
	Selector = "selector",       -- OR: runs children until one succeeds
	Sequence = "sequence",       -- AND: runs children until one fails
	Parallel = "parallel",       -- Runs all children simultaneously
	Decorator = "decorator",     -- Modifies child behavior
	Action = "action",           -- Leaf node that performs action
	Condition = "condition",     -- Leaf node that checks condition
}

function BehaviorTree:__init()
	self:RegisterVars()
	m_Logger:Write("BehaviorTree initialized")
end

function BehaviorTree:RegisterVars()
	-- Registered trees per bot type/role
	---@type table<string, BehaviorNode>
	self.m_Trees = {}

	-- Active tree instances
	---@type table<string, TreeInstance>
	self.m_Instances = {}
end

---@class BehaviorNode
---@field type string
---@field name string
---@field children BehaviorNode[]
---@field action function|nil
---@field condition function|nil
---@field decorator function|nil

---@class TreeInstance
---@field bot Bot
---@field tree BehaviorNode
---@field blackboard table
---@field currentNode BehaviorNode|nil
---@field runningNodes BehaviorNode[]

-- =============================================
-- Tree Building
-- =============================================

---Create a selector node (OR)
---@param p_Name string
---@param p_Children BehaviorNode[]
---@return BehaviorNode
function BehaviorTree:Selector(p_Name, p_Children)
	return {
		type = NodeType.Selector,
		name = p_Name,
		children = p_Children or {},
	}
end

---Create a sequence node (AND)
---@param p_Name string
---@param p_Children BehaviorNode[]
---@return BehaviorNode
function BehaviorTree:Sequence(p_Name, p_Children)
	return {
		type = NodeType.Sequence,
		name = p_Name,
		children = p_Children or {},
	}
end

---Create a parallel node
---@param p_Name string
---@param p_Children BehaviorNode[]
---@param p_SuccessPolicy string "all" or "one"
---@param p_FailurePolicy string "all" or "one"
---@return BehaviorNode
function BehaviorTree:Parallel(p_Name, p_Children, p_SuccessPolicy, p_FailurePolicy)
	return {
		type = NodeType.Parallel,
		name = p_Name,
		children = p_Children or {},
		successPolicy = p_SuccessPolicy or "all",
		failurePolicy = p_FailurePolicy or "one",
	}
end

---Create an action node
---@param p_Name string
---@param p_Action function
---@return BehaviorNode
function BehaviorTree:Action(p_Name, p_Action)
	return {
		type = NodeType.Action,
		name = p_Name,
		action = p_Action,
		children = {},
	}
end

---Create a condition node
---@param p_Name string
---@param p_Condition function
---@return BehaviorNode
function BehaviorTree:Condition(p_Name, p_Condition)
	return {
		type = NodeType.Condition,
		name = p_Name,
		condition = p_Condition,
		children = {},
	}
end

---Create an inverter decorator
---@param p_Child BehaviorNode
---@return BehaviorNode
function BehaviorTree:Inverter(p_Child)
	return {
		type = NodeType.Decorator,
		name = "Inverter",
		decorator = function(status)
			if status == NodeStatus.Success then return NodeStatus.Failure
			elseif status == NodeStatus.Failure then return NodeStatus.Success
			else return status end
		end,
		children = { p_Child },
	}
end

---Create a repeat-until-fail decorator
---@param p_Child BehaviorNode
---@return BehaviorNode
function BehaviorTree:RepeatUntilFail(p_Child)
	return {
		type = NodeType.Decorator,
		name = "RepeatUntilFail",
		decorator = function(status)
			if status == NodeStatus.Failure then return NodeStatus.Success
			else return NodeStatus.Running end
		end,
		children = { p_Child },
	}
end

---Create a succeeder decorator (always success)
---@param p_Child BehaviorNode
---@return BehaviorNode
function BehaviorTree:Succeeder(p_Child)
	return {
		type = NodeType.Decorator,
		name = "Succeeder",
		decorator = function(status)
			return NodeStatus.Success
		end,
		children = { p_Child },
	}
end

-- =============================================
-- Tree Registration
-- =============================================

---Register a behavior tree
---@param p_Name string
---@param p_Tree BehaviorNode
function BehaviorTree:RegisterTree(p_Name, p_Tree)
	self.m_Trees[p_Name] = p_Tree
	m_Logger:Write("Registered tree: " .. p_Name)
end

---Create tree instance for bot
---@param p_Bot Bot
---@param p_TreeName string
---@return TreeInstance|nil
function BehaviorTree:CreateInstance(p_Bot, p_TreeName)
	local s_Tree = self.m_Trees[p_TreeName]
	if not s_Tree then
		m_Logger:Warning("Tree not found: " .. p_TreeName)
		return nil
	end

	local s_Instance = {
		bot = p_Bot,
		tree = s_Tree,
		blackboard = {},
		currentNode = nil,
		runningNodes = {},
	}

	local s_BotName = p_Bot.m_Player and p_Bot.m_Player.name or "unknown"
	self.m_Instances[s_BotName] = s_Instance

	return s_Instance
end

-- =============================================
-- Tree Execution
-- =============================================

---Update behavior tree for bot
---@param p_Bot Bot
---@param p_DeltaTime number
---@return string
function BehaviorTree:Update(p_Bot, p_DeltaTime)
	local s_BotName = p_Bot.m_Player and p_Bot.m_Player.name or "unknown"
	local s_Instance = self.m_Instances[s_BotName]

	if not s_Instance then
		return NodeStatus.Failure
	end

	-- Update blackboard with bot state
	self:UpdateBlackboard(s_Instance, p_Bot)

	-- Execute tree
	return self:ExecuteNode(s_Instance, s_Instance.tree, p_DeltaTime)
end

---Update blackboard with bot state
---@param p_Instance TreeInstance
---@param p_Bot Bot
function BehaviorTree:UpdateBlackboard(p_Instance, p_Bot)
	local s_BB = p_Instance.blackboard

	s_BB.bot = p_Bot
	s_BB.player = p_Bot.m_Player

	if p_Bot.m_Player and p_Bot.m_Player.soldier then
		s_BB.position = p_Bot.m_Player.soldier.worldTransform.trans
		s_BB.isAlive = true
	else
		s_BB.isAlive = false
	end

	s_BB.hasTarget = p_Bot.m_Target ~= nil
	s_BB.target = p_Bot.m_Target
	s_BB.activeState = p_Bot.m_ActiveStateIndex
	s_BB.inVehicle = p_Bot.m_InVehicle
	s_BB.isUnderFire = p_Bot.m_UnderFire
	s_BB.hasOrder = p_Bot.m_TacticalTask ~= nil
end

---Execute a behavior node
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@param p_DeltaTime number
---@return string
function BehaviorTree:ExecuteNode(p_Instance, p_Node, p_DeltaTime)
	if p_Node.type == NodeType.Selector then
		return self:ExecuteSelector(p_Instance, p_Node, p_DeltaTime)

	elseif p_Node.type == NodeType.Sequence then
		return self:ExecuteSequence(p_Instance, p_Node, p_DeltaTime)

	elseif p_Node.type == NodeType.Parallel then
		return self:ExecuteParallel(p_Instance, p_Node, p_DeltaTime)

	elseif p_Node.type == NodeType.Decorator then
		return self:ExecuteDecorator(p_Instance, p_Node, p_DeltaTime)

	elseif p_Node.type == NodeType.Action then
		return self:ExecuteAction(p_Instance, p_Node, p_DeltaTime)

	elseif p_Node.type == NodeType.Condition then
		return self:ExecuteCondition(p_Instance, p_Node)
	end

	return NodeStatus.Failure
end

---Execute selector (OR)
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@param p_DeltaTime number
---@return string
function BehaviorTree:ExecuteSelector(p_Instance, p_Node, p_DeltaTime)
	for _, l_Child in ipairs(p_Node.children) do
		local s_Status = self:ExecuteNode(p_Instance, l_Child, p_DeltaTime)

		if s_Status == NodeStatus.Success then
			return NodeStatus.Success
		elseif s_Status == NodeStatus.Running then
			return NodeStatus.Running
		end
		-- Continue on failure
	end

	return NodeStatus.Failure
end

---Execute sequence (AND)
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@param p_DeltaTime number
---@return string
function BehaviorTree:ExecuteSequence(p_Instance, p_Node, p_DeltaTime)
	for _, l_Child in ipairs(p_Node.children) do
		local s_Status = self:ExecuteNode(p_Instance, l_Child, p_DeltaTime)

		if s_Status == NodeStatus.Failure then
			return NodeStatus.Failure
		elseif s_Status == NodeStatus.Running then
			return NodeStatus.Running
		end
		-- Continue on success
	end

	return NodeStatus.Success
end

---Execute parallel
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@param p_DeltaTime number
---@return string
function BehaviorTree:ExecuteParallel(p_Instance, p_Node, p_DeltaTime)
	local s_SuccessCount = 0
	local s_FailureCount = 0
	local s_RunningCount = 0

	for _, l_Child in ipairs(p_Node.children) do
		local s_Status = self:ExecuteNode(p_Instance, l_Child, p_DeltaTime)

		if s_Status == NodeStatus.Success then
			s_SuccessCount = s_SuccessCount + 1
		elseif s_Status == NodeStatus.Failure then
			s_FailureCount = s_FailureCount + 1
		else
			s_RunningCount = s_RunningCount + 1
		end
	end

	-- Check failure policy
	if p_Node.failurePolicy == "one" and s_FailureCount > 0 then
		return NodeStatus.Failure
	elseif p_Node.failurePolicy == "all" and s_FailureCount == #p_Node.children then
		return NodeStatus.Failure
	end

	-- Check success policy
	if p_Node.successPolicy == "one" and s_SuccessCount > 0 then
		return NodeStatus.Success
	elseif p_Node.successPolicy == "all" and s_SuccessCount == #p_Node.children then
		return NodeStatus.Success
	end

	return NodeStatus.Running
end

---Execute decorator
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@param p_DeltaTime number
---@return string
function BehaviorTree:ExecuteDecorator(p_Instance, p_Node, p_DeltaTime)
	if #p_Node.children == 0 then
		return NodeStatus.Failure
	end

	local s_ChildStatus = self:ExecuteNode(p_Instance, p_Node.children[1], p_DeltaTime)

	if p_Node.decorator then
		return p_Node.decorator(s_ChildStatus)
	end

	return s_ChildStatus
end

---Execute action
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@param p_DeltaTime number
---@return string
function BehaviorTree:ExecuteAction(p_Instance, p_Node, p_DeltaTime)
	if p_Node.action then
		local s_Success, s_Result = pcall(p_Node.action, p_Instance.bot, p_Instance.blackboard, p_DeltaTime)

		if s_Success then
			return s_Result or NodeStatus.Success
		else
			m_Logger:Warning("Action error in " .. p_Node.name .. ": " .. tostring(s_Result))
			return NodeStatus.Failure
		end
	end

	return NodeStatus.Failure
end

---Execute condition
---@param p_Instance TreeInstance
---@param p_Node BehaviorNode
---@return string
function BehaviorTree:ExecuteCondition(p_Instance, p_Node)
	if p_Node.condition then
		local s_Success, s_Result = pcall(p_Node.condition, p_Instance.bot, p_Instance.blackboard)

		if s_Success and s_Result then
			return NodeStatus.Success
		end
	end

	return NodeStatus.Failure
end

-- =============================================
-- Common Conditions
-- =============================================

---Check if bot has target
---@param p_Bot Bot
---@param p_BB table
---@return boolean
function BehaviorTree.Conditions.HasTarget(p_Bot, p_BB)
	return p_BB.hasTarget
end

---Check if bot is alive
---@param p_Bot Bot
---@param p_BB table
---@return boolean
function BehaviorTree.Conditions.IsAlive(p_Bot, p_BB)
	return p_BB.isAlive
end

---Check if bot is under fire
---@param p_Bot Bot
---@param p_BB table
---@return boolean
function BehaviorTree.Conditions.IsUnderFire(p_Bot, p_BB)
	return p_BB.isUnderFire
end

---Check if bot has tactical order
---@param p_Bot Bot
---@param p_BB table
---@return boolean
function BehaviorTree.Conditions.HasOrder(p_Bot, p_BB)
	return p_BB.hasOrder
end

-- =============================================
-- Common Actions
-- =============================================

---Action: Move to target position
---@param p_Bot Bot
---@param p_BB table
---@param p_DeltaTime number
---@return string
function BehaviorTree.Actions.MoveToTarget(p_Bot, p_BB, p_DeltaTime)
	local s_Target = p_BB.moveTarget
	if not s_Target then
		return NodeStatus.Failure
	end

	-- Check if reached
	if p_BB.position and p_BB.position:Distance(s_Target) < 2 then
		return NodeStatus.Success
	end

	-- Continue moving
	p_Bot.m_MoveTarget = s_Target
	return NodeStatus.Running
end

---Action: Attack target
---@param p_Bot Bot
---@param p_BB table
---@param p_DeltaTime number
---@return string
function BehaviorTree.Actions.Attack(p_Bot, p_BB, p_DeltaTime)
	if not p_BB.target then
		return NodeStatus.Failure
	end

	p_Bot._Shoot = true
	return NodeStatus.Running
end

---Action: Take cover
---@param p_Bot Bot
---@param p_BB table
---@param p_DeltaTime number
---@return string
function BehaviorTree.Actions.TakeCover(p_Bot, p_BB, p_DeltaTime)
	-- Would integrate with CoverSystem
	return NodeStatus.Success
end

-- Static tables for conditions and actions
BehaviorTree.Conditions = {}
BehaviorTree.Actions = {}

-- Expose status for external use
BehaviorTree.Status = NodeStatus

-- Singleton
if g_BehaviorTree == nil then
	---@type BehaviorTree
	g_BehaviorTree = BehaviorTree()
end

return g_BehaviorTree
