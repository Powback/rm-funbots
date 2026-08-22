---@class CommandMenu
---@overload fun():CommandMenu
CommandMenu = class('CommandMenu')

---@type Logger
local m_Logger = Logger("CommandMenu", true)

-- Menu states
local MenuState = {
	Closed = "closed",
	Main = "main",
	Movement = "movement",
	Combat = "combat",
	Formation = "formation",
	Tactical = "tactical",
	Target = "target",         -- Selecting a target
}

-- Command categories
local CommandCategory = {
	Movement = "movement",
	Combat = "combat",
	Formation = "formation",
	Tactical = "tactical",
}

-- All available commands
local Commands = {
	-- Movement commands
	{ id = "follow_me", name = "Follow Me", category = "movement", icon = "👤", key = "1" },
	{ id = "move_to", name = "Move To", category = "movement", icon = "➡️", key = "2", requiresTarget = true },
	{ id = "hold_position", name = "Hold Position", category = "movement", icon = "🛑", key = "3" },
	{ id = "fall_back", name = "Fall Back", category = "movement", icon = "⬅️", key = "4" },
	{ id = "regroup", name = "Regroup", category = "movement", icon = "🔄", key = "5" },

	-- Combat commands
	{ id = "attack", name = "Attack", category = "combat", icon = "⚔️", key = "1", requiresTarget = true },
	{ id = "defend", name = "Defend", category = "combat", icon = "🛡️", key = "2", requiresTarget = true },
	{ id = "suppress", name = "Suppress", category = "combat", icon = "🔥", key = "3", requiresTarget = true },
	{ id = "cease_fire", name = "Cease Fire", category = "combat", icon = "✋", key = "4" },
	{ id = "open_fire", name = "Open Fire", category = "combat", icon = "💥", key = "5" },

	-- Formation commands
	{ id = "form_column", name = "Column", category = "formation", icon = "│", key = "1" },
	{ id = "form_line", name = "Line", category = "formation", icon = "─", key = "2" },
	{ id = "form_wedge", name = "Wedge", category = "formation", icon = "∨", key = "3" },
	{ id = "form_diamond", name = "Diamond", category = "formation", icon = "◇", key = "4" },
	{ id = "spread_out", name = "Spread Out", category = "formation", icon = "↔️", key = "5" },
	{ id = "tighten_up", name = "Tighten Up", category = "formation", icon = "↕️", key = "6" },

	-- Tactical commands
	{ id = "flank_left", name = "Flank Left", category = "tactical", icon = "↰", key = "1" },
	{ id = "flank_right", name = "Flank Right", category = "tactical", icon = "↱", key = "2" },
	{ id = "ambush", name = "Set Ambush", category = "tactical", icon = "🎯", key = "3", requiresTarget = true },
	{ id = "breach", name = "Breach & Clear", category = "tactical", icon = "🚪", key = "4", requiresTarget = true },
	{ id = "bounding", name = "Bounding Overwatch", category = "tactical", icon = "⇄", key = "5" },
	{ id = "patrol", name = "Patrol Area", category = "tactical", icon = "🔁", key = "6", requiresTarget = true },
}

-- Key bindings
local KEY_OPEN_MENU = InputDeviceKeys.IDK_T        -- T to open menu
local KEY_QUICK_COMMAND = InputDeviceKeys.IDK_G    -- G for quick commands
local KEY_CLOSE = InputDeviceKeys.IDK_Escape
local KEY_BACK = InputDeviceKeys.IDK_Backspace

function CommandMenu:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("CommandMenu initialized")
end

function CommandMenu:RegisterVars()
	-- Menu state
	self.m_State = MenuState.Closed
	self.m_PreviousState = MenuState.Closed

	-- Selection
	self.m_SelectedIndex = 1
	self.m_SelectedTarget = nil       -- Bot name or "all"
	self.m_TargetPosition = nil       -- Vec3 for position-based commands

	-- Timing
	self.m_MenuOpenTime = 0
	self.m_LastInputTime = 0
	self.m_InputCooldown = 0.15       -- Seconds

	-- Target selection mode
	self.m_IsSelectingTarget = false
	self.m_PendingCommand = nil

	-- Quick command wheel position
	self.m_WheelAngle = 0
	self.m_WheelActive = false

	-- Available bots in squad
	self.m_SquadBots = {}

	-- UI visibility
	self.m_IsVisible = false
end

function CommandMenu:RegisterEvents()
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
	Events:Subscribe('Player:UpdateInput', self, self.OnUpdateInput)
	Events:Subscribe('UI:DrawHud', self, self.OnDrawHud)

	-- Network events
	NetEvents:Subscribe('RMFunBots:SquadBotsUpdate', self, self.OnSquadBotsUpdate)
	NetEvents:Subscribe('RMFunBots:CommandAck', self, self.OnCommandAck)

	-- Console commands
	Console:Register('rmfb_cmd', 'Send command to bots', function(args)
		self:HandleConsoleCommand(args)
	end)
end

-- =============================================
-- Input Handling
-- =============================================

---Handle input updates
---@param p_DeltaTime number
function CommandMenu:OnUpdateInput(p_DeltaTime)
	local s_CurrentTime = SharedUtils:GetTimeMS()

	-- Check input cooldown
	if (s_CurrentTime - self.m_LastInputTime) / 1000 < self.m_InputCooldown then
		return
	end

	-- Open menu
	if InputManager:WentKeyDown(KEY_OPEN_MENU) then
		if self.m_State == MenuState.Closed then
			self:OpenMenu()
		else
			self:CloseMenu()
		end
		self.m_LastInputTime = s_CurrentTime
		return
	end

	-- Quick command wheel (hold)
	if InputManager:IsKeyDown(KEY_QUICK_COMMAND) then
		if not self.m_WheelActive then
			self:OpenQuickWheel()
		end
		self:UpdateQuickWheel()
	elseif self.m_WheelActive then
		self:ExecuteQuickWheelCommand()
		self:CloseQuickWheel()
	end

	-- Menu navigation when open
	if self.m_State ~= MenuState.Closed then
		self:HandleMenuInput(s_CurrentTime)
	end

	-- Target selection mode
	if self.m_IsSelectingTarget then
		self:HandleTargetSelection(s_CurrentTime)
	end
end

---Handle menu input
---@param p_CurrentTime number
function CommandMenu:HandleMenuInput(p_CurrentTime)
	-- Close/back
	if InputManager:WentKeyDown(KEY_CLOSE) then
		self:CloseMenu()
		self.m_LastInputTime = p_CurrentTime
		return
	end

	if InputManager:WentKeyDown(KEY_BACK) then
		self:GoBack()
		self.m_LastInputTime = p_CurrentTime
		return
	end

	-- Number keys for selection
	for i = 1, 9 do
		local s_Key = InputDeviceKeys["IDK_" .. tostring(i)]
		if InputManager:WentKeyDown(s_Key) then
			self:SelectByNumber(i)
			self.m_LastInputTime = p_CurrentTime
			return
		end
	end

	-- Arrow keys / WASD for navigation
	if InputManager:WentKeyDown(InputDeviceKeys.IDK_W) or InputManager:WentKeyDown(InputDeviceKeys.IDK_ArrowUp) then
		self:NavigateUp()
		self.m_LastInputTime = p_CurrentTime
	elseif InputManager:WentKeyDown(InputDeviceKeys.IDK_S) or InputManager:WentKeyDown(InputDeviceKeys.IDK_ArrowDown) then
		self:NavigateDown()
		self.m_LastInputTime = p_CurrentTime
	elseif InputManager:WentKeyDown(InputDeviceKeys.IDK_Return) or InputManager:WentKeyDown(InputDeviceKeys.IDK_Space) then
		self:ConfirmSelection()
		self.m_LastInputTime = p_CurrentTime
	end
end

---Handle target selection input
---@param p_CurrentTime number
function CommandMenu:HandleTargetSelection(p_CurrentTime)
	-- Left click to confirm position
	if InputManager:WentKeyDown(InputDeviceKeys.IDK_Mouse0) then
		self:ConfirmTargetPosition()
		self.m_LastInputTime = p_CurrentTime
		return
	end

	-- Right click to cancel
	if InputManager:WentKeyDown(InputDeviceKeys.IDK_Mouse1) then
		self:CancelTargetSelection()
		self.m_LastInputTime = p_CurrentTime
		return
	end

	-- Update target position from crosshair
	self:UpdateTargetFromCrosshair()
end

-- =============================================
-- Menu State Management
-- =============================================

---Open the command menu
function CommandMenu:OpenMenu()
	self.m_State = MenuState.Main
	self.m_IsVisible = true
	self.m_SelectedIndex = 1
	self.m_MenuOpenTime = SharedUtils:GetTimeMS()

	-- Request squad bots update
	NetEvents:Send('RMFunBots:RequestSquadBots')

	-- Show cursor
	WebUI:ExecuteJS('showCommandMenu(true)')

	m_Logger:Write("Menu opened")
end

---Close the command menu
function CommandMenu:CloseMenu()
	self.m_State = MenuState.Closed
	self.m_IsVisible = false
	self.m_IsSelectingTarget = false
	self.m_PendingCommand = nil

	WebUI:ExecuteJS('showCommandMenu(false)')

	m_Logger:Write("Menu closed")
end

---Go back to previous menu
function CommandMenu:GoBack()
	if self.m_State == MenuState.Main then
		self:CloseMenu()
	else
		self.m_State = MenuState.Main
		self.m_SelectedIndex = 1
	end
end

---Navigate to a category
---@param p_Category string
function CommandMenu:NavigateToCategory(p_Category)
	self.m_PreviousState = self.m_State

	if p_Category == "movement" then
		self.m_State = MenuState.Movement
	elseif p_Category == "combat" then
		self.m_State = MenuState.Combat
	elseif p_Category == "formation" then
		self.m_State = MenuState.Formation
	elseif p_Category == "tactical" then
		self.m_State = MenuState.Tactical
	elseif p_Category == "target" then
		self.m_State = MenuState.Target
	end

	self.m_SelectedIndex = 1
end

-- =============================================
-- Navigation
-- =============================================

function CommandMenu:NavigateUp()
	self.m_SelectedIndex = self.m_SelectedIndex - 1
	local s_Items = self:GetCurrentMenuItems()
	if self.m_SelectedIndex < 1 then
		self.m_SelectedIndex = #s_Items
	end
end

function CommandMenu:NavigateDown()
	self.m_SelectedIndex = self.m_SelectedIndex + 1
	local s_Items = self:GetCurrentMenuItems()
	if self.m_SelectedIndex > #s_Items then
		self.m_SelectedIndex = 1
	end
end

function CommandMenu:SelectByNumber(p_Number)
	local s_Items = self:GetCurrentMenuItems()
	if p_Number <= #s_Items then
		self.m_SelectedIndex = p_Number
		self:ConfirmSelection()
	end
end

function CommandMenu:ConfirmSelection()
	local s_Items = self:GetCurrentMenuItems()
	local s_Item = s_Items[self.m_SelectedIndex]

	if not s_Item then
		return
	end

	-- Main menu - navigate to category
	if self.m_State == MenuState.Main then
		self:NavigateToCategory(s_Item.id)
		return
	end

	-- Target selection menu
	if self.m_State == MenuState.Target then
		self.m_SelectedTarget = s_Item.id
		self:ExecuteCommand(self.m_PendingCommand, self.m_SelectedTarget)
		self:CloseMenu()
		return
	end

	-- Command selection
	if s_Item.requiresTarget then
		-- Need position target - enter target selection mode
		self.m_PendingCommand = s_Item.id
		self.m_IsSelectingTarget = true
		self:CloseMenu()
		-- Keep UI hint visible
		WebUI:ExecuteJS('showTargetHint("' .. s_Item.name .. '")')
	else
		-- Execute immediately for all bots
		self:ExecuteCommand(s_Item.id, "all")
		self:CloseMenu()
	end
end

---Get current menu items
---@return table
function CommandMenu:GetCurrentMenuItems()
	if self.m_State == MenuState.Main then
		return {
			{ id = "movement", name = "Movement", icon = "🚶", key = "1" },
			{ id = "combat", name = "Combat", icon = "⚔️", key = "2" },
			{ id = "formation", name = "Formation", icon = "⬡", key = "3" },
			{ id = "tactical", name = "Tactical", icon = "🎯", key = "4" },
		}
	elseif self.m_State == MenuState.Target then
		local s_Items = {
			{ id = "all", name = "All Squad", icon = "👥", key = "1" },
		}
		for i, l_Bot in ipairs(self.m_SquadBots) do
			s_Items[#s_Items + 1] = {
				id = l_Bot.name,
				name = l_Bot.displayName or l_Bot.name,
				icon = "👤",
				key = tostring(i + 1),
			}
		end
		return s_Items
	else
		-- Filter commands by current category
		local s_Category = nil
		if self.m_State == MenuState.Movement then s_Category = "movement"
		elseif self.m_State == MenuState.Combat then s_Category = "combat"
		elseif self.m_State == MenuState.Formation then s_Category = "formation"
		elseif self.m_State == MenuState.Tactical then s_Category = "tactical"
		end

		local s_Items = {}
		for _, l_Cmd in ipairs(Commands) do
			if l_Cmd.category == s_Category then
				s_Items[#s_Items + 1] = l_Cmd
			end
		end
		return s_Items
	end
end

-- =============================================
-- Target Selection
-- =============================================

---Update target from crosshair raycast
function CommandMenu:UpdateTargetFromCrosshair()
	local s_LocalPlayer = PlayerManager:GetLocalPlayer()
	if not s_LocalPlayer or not s_LocalPlayer.soldier then
		return
	end

	local s_Transform = s_LocalPlayer.soldier.worldTransform
	local s_From = s_Transform.trans + Vec3(0, 1.6, 0) -- Eye height
	local s_Forward = s_Transform.forward
	local s_To = s_From + s_Forward * 200 -- 200m range

	local s_Hit = RaycastManager:Raycast(s_From, s_To, RayCastFlags.DontCheckWater | RayCastFlags.DontCheckCharacter)

	if s_Hit then
		self.m_TargetPosition = s_Hit.position
	else
		self.m_TargetPosition = s_To
	end
end

---Confirm target position
function CommandMenu:ConfirmTargetPosition()
	if self.m_PendingCommand and self.m_TargetPosition then
		self:ExecuteCommand(self.m_PendingCommand, "all", self.m_TargetPosition)
	end

	self.m_IsSelectingTarget = false
	self.m_PendingCommand = nil
	self.m_TargetPosition = nil

	WebUI:ExecuteJS('hideTargetHint()')
end

---Cancel target selection
function CommandMenu:CancelTargetSelection()
	self.m_IsSelectingTarget = false
	self.m_PendingCommand = nil
	self.m_TargetPosition = nil

	WebUI:ExecuteJS('hideTargetHint()')
end

-- =============================================
-- Quick Command Wheel
-- =============================================

---Open quick command wheel
function CommandMenu:OpenQuickWheel()
	self.m_WheelActive = true
	self.m_WheelAngle = 0

	WebUI:ExecuteJS('showQuickWheel(true)')
end

---Update quick wheel from mouse
function CommandMenu:UpdateQuickWheel()
	-- Get mouse delta to update angle
	local s_MouseX = InputManager:GetMouseDeltaX()
	local s_MouseY = InputManager:GetMouseDeltaY()

	if math.abs(s_MouseX) > 5 or math.abs(s_MouseY) > 5 then
		self.m_WheelAngle = math.atan2(s_MouseY, s_MouseX)
	end

	-- Update UI
	WebUI:ExecuteJS('updateQuickWheel(' .. tostring(self.m_WheelAngle) .. ')')
end

---Execute command from quick wheel
function CommandMenu:ExecuteQuickWheelCommand()
	-- Quick wheel commands (8 segments)
	local s_QuickCommands = {
		"follow_me",      -- Top
		"move_to",        -- Top-right
		"attack",         -- Right
		"suppress",       -- Bottom-right
		"hold_position",  -- Bottom
		"fall_back",      -- Bottom-left
		"defend",         -- Left
		"cease_fire",     -- Top-left
	}

	-- Convert angle to segment (0 = top, clockwise)
	local s_NormalizedAngle = self.m_WheelAngle + math.pi
	local s_Segment = math.floor((s_NormalizedAngle / (math.pi * 2)) * 8) + 1
	s_Segment = ((s_Segment - 1) % 8) + 1

	local s_CommandId = s_QuickCommands[s_Segment]
	if s_CommandId then
		-- Find command
		for _, l_Cmd in ipairs(Commands) do
			if l_Cmd.id == s_CommandId then
				if l_Cmd.requiresTarget then
					self.m_PendingCommand = s_CommandId
					self.m_IsSelectingTarget = true
					WebUI:ExecuteJS('showTargetHint("' .. l_Cmd.name .. '")')
				else
					self:ExecuteCommand(s_CommandId, "all")
				end
				break
			end
		end
	end
end

---Close quick wheel
function CommandMenu:CloseQuickWheel()
	self.m_WheelActive = false
	WebUI:ExecuteJS('showQuickWheel(false)')
end

-- =============================================
-- Command Execution
-- =============================================

---Execute a command
---@param p_CommandId string
---@param p_Target string "all" or bot name
---@param p_Position Vec3|nil
function CommandMenu:ExecuteCommand(p_CommandId, p_Target, p_Position)
	m_Logger:Write("Executing command: " .. p_CommandId .. " target: " .. tostring(p_Target))

	-- Send to server
	NetEvents:Send('RMFunBots:PlayerCommand', {
		command = p_CommandId,
		target = p_Target,
		position = p_Position and {
			x = p_Position.x,
			y = p_Position.y,
			z = p_Position.z,
		} or nil,
	})

	-- Show feedback
	local s_CommandName = p_CommandId
	for _, l_Cmd in ipairs(Commands) do
		if l_Cmd.id == p_CommandId then
			s_CommandName = l_Cmd.name
			break
		end
	end

	WebUI:ExecuteJS('showCommandFeedback("' .. s_CommandName .. '", "' .. tostring(p_Target) .. '")')
end

---Handle console command
---@param p_Args string[]
function CommandMenu:HandleConsoleCommand(p_Args)
	if #p_Args < 1 then
		m_Logger:Write("Usage: rmfb_cmd <command> [target] [x y z]")
		m_Logger:Write("Commands: " .. self:GetCommandList())
		return
	end

	local s_CommandId = p_Args[1]
	local s_Target = p_Args[2] or "all"
	local s_Position = nil

	if #p_Args >= 5 then
		s_Position = Vec3(tonumber(p_Args[3]), tonumber(p_Args[4]), tonumber(p_Args[5]))
	end

	self:ExecuteCommand(s_CommandId, s_Target, s_Position)
end

---Get list of commands for help
---@return string
function CommandMenu:GetCommandList()
	local s_List = {}
	for _, l_Cmd in ipairs(Commands) do
		s_List[#s_List + 1] = l_Cmd.id
	end
	return table.concat(s_List, ", ")
end

-- =============================================
-- Network Events
-- =============================================

---Handle squad bots update
---@param p_Data table
function CommandMenu:OnSquadBotsUpdate(p_Data)
	self.m_SquadBots = p_Data.bots or {}
end

---Handle command acknowledgment
---@param p_Data table
function CommandMenu:OnCommandAck(p_Data)
	local s_BotName = p_Data.botName
	local s_Response = p_Data.response

	WebUI:ExecuteJS('showBotAck("' .. s_BotName .. '", "' .. s_Response .. '")')
end

-- =============================================
-- Update & Rendering
-- =============================================

---Main update
---@param p_DeltaTime number
function CommandMenu:OnUpdate(p_DeltaTime)
	-- Update UI state
	if self.m_IsVisible then
		local s_MenuData = {
			state = self.m_State,
			items = self:GetCurrentMenuItems(),
			selectedIndex = self.m_SelectedIndex,
		}

		WebUI:ExecuteJS('updateCommandMenu(' .. json.encode(s_MenuData) .. ')')
	end

	-- Update target indicator
	if self.m_IsSelectingTarget and self.m_TargetPosition then
		-- Would draw 3D marker at target position
	end
end

---Draw HUD elements
function CommandMenu:OnDrawHud()
	-- Draw target position marker if selecting
	if self.m_IsSelectingTarget and self.m_TargetPosition then
		-- 3D marker rendering would go here
	end
end

-- Singleton
if g_CommandMenu == nil then
	---@type CommandMenu
	g_CommandMenu = CommandMenu()
end

return g_CommandMenu
