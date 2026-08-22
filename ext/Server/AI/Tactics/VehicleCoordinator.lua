---@class VehicleCoordinator
---@overload fun():VehicleCoordinator
VehicleCoordinator = class('VehicleCoordinator')

---@type Logger
local m_Logger = Logger("VehicleCoordinator", true)

-- Vehicle roles
local VehicleRole = {
	Driver = "driver",
	Gunner = "gunner",
	Commander = "commander",
	Passenger = "passenger"
}

-- Vehicle squad types (from RM)
local VehicleSquadType = {
	IFV = "IFV",
	Tank = "TANK",
	AntiAir = "ANTIAIR",
	ScoutHeli = "SCOUT_HELI",
	TransportHeli = "TRANSPORT_HELI",
	CASHeli = "CAS_HELI",
	CASJet = "CAS_JET"
}

-- Vehicle behavior modes
local VehicleBehavior = {
	Patrol = "patrol",
	Attack = "attack",
	Support = "support",
	Transport = "transport",
	Defend = "defend",
	Retreat = "retreat"
}

-- Configuration
local VEHICLE_CONFIG = {
	-- Crew management
	MinCrewSize = 2,               -- Minimum crew to operate vehicle
	OptimalCrewSize = 3,           -- Ideal crew size

	-- Movement
	PatrolSpeed = 0.5,             -- Speed multiplier for patrol
	AttackSpeed = 0.7,             -- Speed multiplier for attack
	RetreatSpeed = 1.0,            -- Speed multiplier for retreat
	ConvoySpacing = 20,            -- Meters between vehicles in convoy

	-- Combat
	EngagementRange = {
		Tank = 500,
		IFV = 400,
		AntiAir = 600,
		Helicopter = 800,
		Jet = 1000
	},

	-- Support
	InfantrySupportRange = 100,    -- Stay within this range of infantry
	TransportDropoffRange = 30,    -- Distance from objective to drop troops

	-- Safety
	MinHealthToRetreat = 0.3,      -- Retreat at 30% health
	RepairAtHealth = 0.5,          -- Seek repair at 50% health
}

function VehicleCoordinator:__init()
	self:RegisterVars()
	self:RegisterEvents()
end

function VehicleCoordinator:RegisterVars()
	-- Track vehicle crews
	---@type table<integer, VehicleCrew>
	self.m_VehicleCrews = {} -- Key: vehicle entity instanceId

	-- Track vehicle objectives
	---@type table<integer, VehicleObjective>
	self.m_VehicleObjectives = {}

	-- Track convoy membership
	---@type table<integer, ConvoyData>
	self.m_Convoys = {}
end

---@class VehicleCrew
---@field vehicleEntity ControllableEntity
---@field vehicleType string
---@field driver string|nil  -- Bot name
---@field gunner string|nil  -- Bot name
---@field commander string|nil -- Bot name
---@field passengers string[] -- Bot names
---@field behavior string
---@field health number

---@class VehicleObjective
---@field position Vec3
---@field type string
---@field priority integer
---@field assignedTime number

---@class ConvoyData
---@field leadVehicle integer  -- Entity instanceId
---@field followers integer[]  -- Entity instanceIds
---@field destination Vec3
---@field formation string

function VehicleCoordinator:RegisterEvents()
	-- Listen for vehicle enter/exit
	Events:Subscribe('Vehicle:Enter', self, self.OnVehicleEnter)
	Events:Subscribe('Vehicle:Exit', self, self.OnVehicleExit)

	-- Listen for vehicle damage
	Events:Subscribe('Vehicle:Damage', self, self.OnVehicleDamage)

	-- Listen for vehicle destruction
	Events:Subscribe('Vehicle:Destroyed', self, self.OnVehicleDestroyed)
end

-- =============================================
-- Crew Management
-- =============================================

---Get or create vehicle crew data
---@param p_VehicleEntity ControllableEntity
---@return VehicleCrew|nil
function VehicleCoordinator:GetVehicleCrew(p_VehicleEntity)
	if not p_VehicleEntity then
		return nil
	end

	local s_VehicleId = p_VehicleEntity.instanceId

	if not self.m_VehicleCrews[s_VehicleId] then
		self.m_VehicleCrews[s_VehicleId] = {
			vehicleEntity = p_VehicleEntity,
			vehicleType = self:GetVehicleType(p_VehicleEntity),
			driver = nil,
			gunner = nil,
			commander = nil,
			passengers = {},
			behavior = VehicleBehavior.Patrol,
			health = 1.0
		}
	end

	return self.m_VehicleCrews[s_VehicleId]
end

---Assign a bot to a vehicle role
---@param p_Bot Bot
---@param p_VehicleEntity ControllableEntity
---@param p_Role string
function VehicleCoordinator:AssignBotToVehicle(p_Bot, p_VehicleEntity, p_Role)
	if not p_Bot or not p_Bot.m_Player or not p_VehicleEntity then
		return
	end

	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return
	end

	local s_BotName = p_Bot.m_Player.name

	-- Remove from any existing assignment
	self:RemoveBotFromVehicle(p_Bot)

	-- Assign to new role
	if p_Role == VehicleRole.Driver then
		s_Crew.driver = s_BotName
	elseif p_Role == VehicleRole.Gunner then
		s_Crew.gunner = s_BotName
	elseif p_Role == VehicleRole.Commander then
		s_Crew.commander = s_BotName
	else
		s_Crew.passengers[#s_Crew.passengers + 1] = s_BotName
	end

	-- Set bot's vehicle role
	p_Bot.m_VehicleRole = p_Role
	p_Bot.m_VehicleEntity = p_VehicleEntity

	m_Logger:Write("Assigned " .. s_BotName .. " as " .. p_Role .. " in vehicle")
end

---Remove a bot from their vehicle role
---@param p_Bot Bot
function VehicleCoordinator:RemoveBotFromVehicle(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return
	end

	local s_BotName = p_Bot.m_Player.name

	-- Search all vehicles for this bot
	for l_VehicleId, l_Crew in pairs(self.m_VehicleCrews) do
		if l_Crew.driver == s_BotName then
			l_Crew.driver = nil
		elseif l_Crew.gunner == s_BotName then
			l_Crew.gunner = nil
		elseif l_Crew.commander == s_BotName then
			l_Crew.commander = nil
		else
			-- Check passengers
			for l_Index = #l_Crew.passengers, 1, -1 do
				if l_Crew.passengers[l_Index] == s_BotName then
					table.remove(l_Crew.passengers, l_Index)
				end
			end
		end
	end

	-- Clear bot's vehicle data
	p_Bot.m_VehicleRole = nil
	p_Bot.m_VehicleEntity = nil
end

---Get the best role for a bot in a vehicle
---@param p_VehicleEntity ControllableEntity
---@return string|nil Role, integer|nil entryIndex
function VehicleCoordinator:GetBestAvailableRole(p_VehicleEntity)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return nil, nil
	end

	-- Priority: Driver > Gunner > Commander > Passenger
	if not s_Crew.driver then
		return VehicleRole.Driver, 0 -- Entry 0 is usually driver
	elseif not s_Crew.gunner then
		return VehicleRole.Gunner, 1 -- Entry 1 is usually gunner
	elseif not s_Crew.commander and p_VehicleEntity.entryCount > 2 then
		return VehicleRole.Commander, 2
	else
		-- Find available passenger seat
		for l_Entry = 3, p_VehicleEntity.entryCount - 1 do
			local s_PlayerInSeat = p_VehicleEntity:GetPlayerInEntry(l_Entry)
			if not s_PlayerInSeat then
				return VehicleRole.Passenger, l_Entry
			end
		end
	end

	return nil, nil
end

---Check if vehicle has minimum crew
---@param p_VehicleEntity ControllableEntity
---@return boolean
function VehicleCoordinator:HasMinimumCrew(p_VehicleEntity)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return false
	end

	local s_CrewCount = 0
	if s_Crew.driver then s_CrewCount = s_CrewCount + 1 end
	if s_Crew.gunner then s_CrewCount = s_CrewCount + 1 end
	if s_Crew.commander then s_CrewCount = s_CrewCount + 1 end

	return s_CrewCount >= VEHICLE_CONFIG.MinCrewSize
end

-- =============================================
-- Vehicle Behavior
-- =============================================

---Set vehicle behavior mode
---@param p_VehicleEntity ControllableEntity
---@param p_Behavior string
---@param p_ObjectivePosition Vec3|nil
function VehicleCoordinator:SetVehicleBehavior(p_VehicleEntity, p_Behavior, p_ObjectivePosition)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return
	end

	s_Crew.behavior = p_Behavior

	if p_ObjectivePosition then
		self.m_VehicleObjectives[p_VehicleEntity.instanceId] = {
			position = p_ObjectivePosition,
			type = p_Behavior,
			priority = self:GetBehaviorPriority(p_Behavior),
			assignedTime = SharedUtils:GetTimeMS()
		}
	end

	-- Notify crew of behavior change
	self:NotifyCrewOfBehavior(s_Crew, p_Behavior, p_ObjectivePosition)

	m_Logger:Write("Vehicle behavior set to: " .. p_Behavior)
end

---Get behavior priority (higher = more important)
---@param p_Behavior string
---@return integer
function VehicleCoordinator:GetBehaviorPriority(p_Behavior)
	local s_Priorities = {
		[VehicleBehavior.Retreat] = 100,
		[VehicleBehavior.Attack] = 80,
		[VehicleBehavior.Defend] = 70,
		[VehicleBehavior.Support] = 60,
		[VehicleBehavior.Transport] = 50,
		[VehicleBehavior.Patrol] = 30
	}
	return s_Priorities[p_Behavior] or 0
end

---Notify crew members of behavior change
---@param p_Crew VehicleCrew
---@param p_Behavior string
---@param p_Objective Vec3|nil
function VehicleCoordinator:NotifyCrewOfBehavior(p_Crew, p_Behavior, p_Objective)
	local s_AllCrew = { p_Crew.driver, p_Crew.gunner, p_Crew.commander }
	for _, l_Passenger in ipairs(p_Crew.passengers) do
		s_AllCrew[#s_AllCrew + 1] = l_Passenger
	end

	for _, l_BotName in ipairs(s_AllCrew) do
		if l_BotName then
			local s_Bot = self:GetBot(l_BotName)
			if s_Bot then
				s_Bot.m_VehicleBehavior = p_Behavior
				s_Bot.m_VehicleObjective = p_Objective
			end
		end
	end
end

-- =============================================
-- Convoy Management
-- =============================================

---Create a convoy from multiple vehicles
---@param p_LeadVehicle ControllableEntity
---@param p_FollowerVehicles ControllableEntity[]
---@param p_Destination Vec3
function VehicleCoordinator:CreateConvoy(p_LeadVehicle, p_FollowerVehicles, p_Destination)
	local s_ConvoyId = p_LeadVehicle.instanceId

	local s_FollowerIds = {}
	for _, l_Vehicle in ipairs(p_FollowerVehicles) do
		s_FollowerIds[#s_FollowerIds + 1] = l_Vehicle.instanceId
	end

	self.m_Convoys[s_ConvoyId] = {
		leadVehicle = s_ConvoyId,
		followers = s_FollowerIds,
		destination = p_Destination,
		formation = "column"
	}

	-- Set lead vehicle behavior
	self:SetVehicleBehavior(p_LeadVehicle, VehicleBehavior.Patrol, p_Destination)

	-- Set follower behaviors
	for l_Index, l_Vehicle in ipairs(p_FollowerVehicles) do
		local s_Crew = self:GetVehicleCrew(l_Vehicle)
		if s_Crew then
			s_Crew.behavior = VehicleBehavior.Patrol

			-- Notify driver to follow
			if s_Crew.driver then
				local s_Bot = self:GetBot(s_Crew.driver)
				if s_Bot then
					s_Bot.m_ConvoyLeader = p_LeadVehicle
					s_Bot.m_ConvoyPosition = l_Index
					s_Bot.m_ConvoySpacing = VEHICLE_CONFIG.ConvoySpacing * l_Index
				end
			end
		end
	end

	m_Logger:Write("Created convoy with " .. (1 + #p_FollowerVehicles) .. " vehicles")
end

---Disband a convoy
---@param p_LeadVehicleId integer
function VehicleCoordinator:DisbandConvoy(p_LeadVehicleId)
	local s_Convoy = self.m_Convoys[p_LeadVehicleId]
	if not s_Convoy then
		return
	end

	-- Clear convoy data from followers
	for _, l_FollowerId in ipairs(s_Convoy.followers) do
		local s_Crew = self.m_VehicleCrews[l_FollowerId]
		if s_Crew and s_Crew.driver then
			local s_Bot = self:GetBot(s_Crew.driver)
			if s_Bot then
				s_Bot.m_ConvoyLeader = nil
				s_Bot.m_ConvoyPosition = nil
				s_Bot.m_ConvoySpacing = nil
			end
		end
	end

	self.m_Convoys[p_LeadVehicleId] = nil
	m_Logger:Write("Convoy disbanded")
end

-- =============================================
-- Infantry Support
-- =============================================

---Assign vehicle to support infantry squad
---@param p_VehicleEntity ControllableEntity
---@param p_TeamId integer
---@param p_SquadId integer
function VehicleCoordinator:AssignInfantrySupport(p_VehicleEntity, p_TeamId, p_SquadId)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return
	end

	s_Crew.behavior = VehicleBehavior.Support
	s_Crew.supportSquadTeam = p_TeamId
	s_Crew.supportSquadId = p_SquadId

	-- Notify driver
	if s_Crew.driver then
		local s_Bot = self:GetBot(s_Crew.driver)
		if s_Bot then
			s_Bot.m_VehicleBehavior = VehicleBehavior.Support
			s_Bot.m_SupportSquadTeam = p_TeamId
			s_Bot.m_SupportSquadId = p_SquadId
			s_Bot.m_SupportRange = VEHICLE_CONFIG.InfantrySupportRange
		end
	end

	m_Logger:Write("Vehicle assigned to support squad " .. p_SquadId)
end

-- =============================================
-- Transport Operations
-- =============================================

---Start a transport mission
---@param p_VehicleEntity ControllableEntity
---@param p_DestinationPosition Vec3
---@param p_Passengers Bot[]
function VehicleCoordinator:StartTransportMission(p_VehicleEntity, p_DestinationPosition, p_Passengers)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return
	end

	s_Crew.behavior = VehicleBehavior.Transport
	s_Crew.transportDestination = p_DestinationPosition
	s_Crew.transportPassengers = {}

	-- Load passengers
	for _, l_Bot in ipairs(p_Passengers) do
		if l_Bot and l_Bot.m_Player then
			s_Crew.transportPassengers[#s_Crew.transportPassengers + 1] = l_Bot.m_Player.name

			-- Signal bot to board vehicle
			l_Bot.m_SquadTask = "board_transport"
			l_Bot.m_TransportVehicle = p_VehicleEntity
		end
	end

	-- Notify driver
	if s_Crew.driver then
		local s_Bot = self:GetBot(s_Crew.driver)
		if s_Bot then
			s_Bot.m_VehicleBehavior = VehicleBehavior.Transport
			s_Bot.m_TransportDestination = p_DestinationPosition
			s_Bot.m_WaitingForPassengers = true
		end
	end

	m_Logger:Write("Transport mission started with " .. #p_Passengers .. " passengers")
end

---Called when transport reaches destination
---@param p_VehicleEntity ControllableEntity
function VehicleCoordinator:OnTransportArrived(p_VehicleEntity)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return
	end

	-- Signal all passengers to disembark
	for _, l_PassengerName in ipairs(s_Crew.passengers) do
		local s_Bot = self:GetBot(l_PassengerName)
		if s_Bot then
			s_Bot.m_SquadTask = "disembark"
		end
	end

	-- Reset transport state
	s_Crew.transportDestination = nil
	s_Crew.transportPassengers = nil

	m_Logger:Write("Transport arrived at destination")
end

-- =============================================
-- Event Handlers
-- =============================================

---Handle vehicle enter event
---@param p_VehicleEntity ControllableEntity
---@param p_Player Player
---@param p_EntryIndex integer
function VehicleCoordinator:OnVehicleEnter(p_VehicleEntity, p_Player, p_EntryIndex)
	if not p_VehicleEntity or not p_Player then
		return
	end

	-- Check if player is a bot
	local s_Bot = self:GetBotByPlayer(p_Player)
	if not s_Bot then
		return
	end

	-- Determine role based on entry
	local s_Role = VehicleRole.Passenger
	if p_EntryIndex == 0 then
		s_Role = VehicleRole.Driver
	elseif p_EntryIndex == 1 then
		s_Role = VehicleRole.Gunner
	elseif p_EntryIndex == 2 then
		s_Role = VehicleRole.Commander
	end

	self:AssignBotToVehicle(s_Bot, p_VehicleEntity, s_Role)
end

---Handle vehicle exit event
---@param p_VehicleEntity ControllableEntity
---@param p_Player Player
function VehicleCoordinator:OnVehicleExit(p_VehicleEntity, p_Player)
	if not p_Player then
		return
	end

	local s_Bot = self:GetBotByPlayer(p_Player)
	if s_Bot then
		self:RemoveBotFromVehicle(s_Bot)
	end
end

---Handle vehicle damage event
---@param p_VehicleEntity ControllableEntity
---@param p_Damage number
---@param p_Source Entity|nil
function VehicleCoordinator:OnVehicleDamage(p_VehicleEntity, p_Damage, p_Source)
	local s_Crew = self:GetVehicleCrew(p_VehicleEntity)
	if not s_Crew then
		return
	end

	-- Update health tracking
	-- Note: Actual health calculation would need vehicle health component
	s_Crew.health = s_Crew.health - (p_Damage / 1000) -- Simplified

	-- Check for retreat threshold
	if s_Crew.health <= VEHICLE_CONFIG.MinHealthToRetreat then
		m_Logger:Write("Vehicle health critical - initiating retreat")
		self:SetVehicleBehavior(p_VehicleEntity, VehicleBehavior.Retreat, nil)

		-- Signal all crew to bail if critically low
		if s_Crew.health <= 0.1 then
			self:OrderCrewBailout(s_Crew)
		end
	elseif s_Crew.health <= VEHICLE_CONFIG.RepairAtHealth then
		-- Seek repair
		-- Could find nearest repair station/FOB
	end
end

---Handle vehicle destruction
---@param p_VehicleEntity ControllableEntity
function VehicleCoordinator:OnVehicleDestroyed(p_VehicleEntity)
	local s_VehicleId = p_VehicleEntity.instanceId

	-- Clean up crew data
	self.m_VehicleCrews[s_VehicleId] = nil
	self.m_VehicleObjectives[s_VehicleId] = nil

	-- Remove from any convoy
	self.m_Convoys[s_VehicleId] = nil
	for l_ConvoyId, l_Convoy in pairs(self.m_Convoys) do
		for l_Index = #l_Convoy.followers, 1, -1 do
			if l_Convoy.followers[l_Index] == s_VehicleId then
				table.remove(l_Convoy.followers, l_Index)
			end
		end
	end

	m_Logger:Write("Vehicle destroyed, cleaned up coordination data")
end

---Order all crew to bail out
---@param p_Crew VehicleCrew
function VehicleCoordinator:OrderCrewBailout(p_Crew)
	local s_AllCrew = { p_Crew.driver, p_Crew.gunner, p_Crew.commander }
	for _, l_Passenger in ipairs(p_Crew.passengers) do
		s_AllCrew[#s_AllCrew + 1] = l_Passenger
	end

	for _, l_BotName in ipairs(s_AllCrew) do
		if l_BotName then
			local s_Bot = self:GetBot(l_BotName)
			if s_Bot then
				s_Bot.m_SquadTask = "bail_out"
				-- FunBots vehicle exit would be triggered here
			end
		end
	end

	m_Logger:Write("Ordered crew bailout")
end

-- =============================================
-- Update Logic
-- =============================================

---Main update function
---@param p_DeltaTime number
function VehicleCoordinator:OnUpdate(p_DeltaTime)
	for l_VehicleId, l_Crew in pairs(self.m_VehicleCrews) do
		self:UpdateVehicle(l_Crew, p_DeltaTime)
	end
end

---Update a single vehicle
---@param p_Crew VehicleCrew
---@param p_DeltaTime number
function VehicleCoordinator:UpdateVehicle(p_Crew, p_DeltaTime)
	-- Update crew role assignments if needed
	-- Check if vehicle needs new behavior based on situation
	-- Update convoy following
end

-- =============================================
-- Utility Functions
-- =============================================

---Get vehicle type from entity
---@param p_VehicleEntity ControllableEntity
---@return string
function VehicleCoordinator:GetVehicleType(p_VehicleEntity)
	-- This would inspect the vehicle's VehicleEntityData to determine type
	-- Simplified version:
	local s_Name = tostring(p_VehicleEntity.typeInfo.name):lower()

	if s_Name:find("tank") then
		return "Tank"
	elseif s_Name:find("ifv") or s_Name:find("apc") or s_Name:find("lav") then
		return "IFV"
	elseif s_Name:find("aa") or s_Name:find("anti") then
		return "AntiAir"
	elseif s_Name:find("heli") or s_Name:find("chopper") then
		return "Helicopter"
	elseif s_Name:find("jet") or s_Name:find("plane") then
		return "Jet"
	else
		return "Transport"
	end
end

---Get a bot by name
---@param p_BotName string
---@return Bot|nil
function VehicleCoordinator:GetBot(p_BotName)
	local s_Success, s_BotManager = pcall(function()
		return require('BotManager')
	end)

	if s_Success and s_BotManager then
		return s_BotManager:GetBotByName(p_BotName)
	end

	return nil
end

---Get a bot by player
---@param p_Player Player
---@return Bot|nil
function VehicleCoordinator:GetBotByPlayer(p_Player)
	if not p_Player then
		return nil
	end

	return self:GetBot(p_Player.name)
end

---Clean up on level destroy
function VehicleCoordinator:OnLevelDestroy()
	self.m_VehicleCrews = {}
	self.m_VehicleObjectives = {}
	self.m_Convoys = {}
end

-- Singleton
if g_VehicleCoordinator == nil then
	---@type VehicleCoordinator
	g_VehicleCoordinator = VehicleCoordinator()
end

return g_VehicleCoordinator
