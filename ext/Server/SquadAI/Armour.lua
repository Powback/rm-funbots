-- Armour: a squad whose objective names one of RealityMod's armoured vehicles (objective.armour, CommanderAI) crews it.
-- Ported from SquadAI/legacy/SquadLeaderAI.lua onto fun-bots' cross-mod API (FunBots:Command enter / drive / exit) and
-- RealityMod's events (RMCommander:ClaimVehicle / ChangeKit / ReleaseVehicle: its rules decide who gets a key or a kit).
--
--   claim      the vehicle stands within reach: the leader asks RealityMod for its key. No vehicle: the squad fights on
--              foot like any other and looks again now and then (a crew without a tank is no use standing around)
--   mount      the crew puts the Crewman kit on, walks to the vehicle and gets in
--   drive      to STANDOFF metres from the objective
--   overwatch  stands there; fun-bots' bots fire from their seats at whatever they see. Nobody to fire at for IDLE
--              seconds: closer by STEP metres, down to CLOSEST
--   leave      other orders, or the vehicle can't go on: everybody out, one per tick, the driver last, key handed back
--
-- The crew is the leader and CREW - 1 others; the rest of the squad goes to the objective on foot.

local LOG = '[SquadLeaderAI] '
local m_Bots = require('SquadAI/Bots')

local KIT = 'Crewman'
local CREW = 3                 -- driver, gunner, commander
local STANDOFF = 110.0         -- metres from the objective where it stops
local IDLE = 75.0              -- seconds without a target in position: closer in (a tank once stood 6 minutes for nothing)
local STEP = 30.0              -- metres...
local CLOSEST = 50.0           -- ...down to this far from the objective
local FIND_RANGE = 500.0       -- metres: a vehicle this close to the leader is fetched
local FIND_EVERY = 15.0        -- seconds between two looks for it
local ENEMY_RANGE = 60.0       -- metres: no enemy this close to it
local CLAIM_WAIT = 3.0         -- seconds for RealityMod's answer
local CLAIM_RETRY = 60.0       -- seconds after RealityMod refused the key
local KIT_RETRY = 30.0         -- seconds between two asks for the kit
local GET_IN = 6.0             -- metres from the vehicle: get in
local WALK_EVERY = 8.0         -- seconds between routes to the vehicle
local ENTER_EVERY = 2.0        -- seconds between tries to get in
local MOUNT_TIMEOUT = 180.0    -- seconds until the driver sits in it (it can be FIND_RANGE away)
local MOUNT_WAIT = 30.0        -- seconds the driver waits for the others
local MOUNT_NEAR = 60.0        -- metres from the vehicle: a crew member this close is still waited for...
local MOUNT_ALONE = 180.0      -- seconds a driver waits for a second man: alone he can drive the gun about, not fire it
local MOUNT_LONG = 60.0        -- ... so many seconds: a LAV left half a second before its third man got in
local DRIVE_RETRY = 10.0       -- seconds after a drive that failed
local DRIVE_TRIES = 3          -- drives that fail in a row
local FIGHT_FROM = 250.0       -- metres: stuck this close to the objective it fights from there
local NO_USE = 200.0          -- metres: a road that ends farther from the objective is no use, the commander gives another one
local RETARGET = 20.0          -- metres the objective moved: drives on
local HALT_MAX = 6.0           -- seconds until the crew gets out of a vehicle that still rolls
local REST = 120.0             -- seconds before the squad looks for a vehicle again
local AVOID = 420.0            -- seconds a vehicle that did not work out is left alone
local ESCORT_RING = 12.0       -- metres around the objective for those on foot

local Armour = class('Armour')

function Armour:__init()
	self.m_Avoid = {} -- vehicle instanceId -> until
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_Avoid = {} end)
end

local function _Log(p_State, p_Text)
	print(LOG .. string.format('squad %d/%d: %s', p_State.Team, p_State.Squad, p_Text))
end

local function _Report(p_State, p_Kind, p_Text, p_Pos)
	Events:Dispatch('RMCommander:SquadReport', p_State.Team, p_State.Squad, p_Kind, p_Text, p_Pos.x, p_Pos.y, p_Pos.z)
end

---The nearest vehicle of that RealityMod name (VehicleEntityData.nameSid) nobody drives, no enemy near it.
function Armour:_Find(p_State, p_Name, p_Position, p_Now)
	local s_Best, s_BestDistance = nil, FIND_RANGE
	local s_Iterator = EntityManager:GetIterator('ServerVehicleEntity')
	local s_Entity = s_Iterator:Next()
	while s_Entity ~= nil do
		pcall(function() -- an entity on its way out has no transform any more
			local s_Vehicle = ControllableEntity(s_Entity)
			local s_Distance = s_Vehicle.transform.trans:Distance(p_Position)
			if s_Distance < s_BestDistance and s_Vehicle.entryCount >= 2 and (self.m_Avoid[s_Vehicle.instanceId] or 0) <= p_Now
				and VehicleEntityData(s_Vehicle.data).nameSid == p_Name and s_Vehicle:GetPlayerInEntry(0) == nil
				and m_Bots:EnemyNear(p_State.Team, s_Vehicle.transform.trans, ENEMY_RANGE) == nil then
				s_Best, s_BestDistance = s_Vehicle, s_Distance
			end
		end)
		s_Entity = s_Iterator:Next()
	end
	return s_Best, s_BestDistance
end

local function _Aboard(p_Armour, p_Bot)
	local s_Vehicle, s_Seat = m_Bots:Seat(p_Bot)
	if s_Vehicle == nil then return false end
	local s_Ok, s_Id = pcall(function() return s_Vehicle.instanceId end)
	return s_Ok and s_Id == p_Armour.Id, s_Seat
end

---Is this player of the squad's vehicle crew (it wears the Crewman kit)?
function Armour:IsCrew(p_State, p_PlayerId)
	return p_State.Armour ~= nil and p_State.Armour.Claimed == true and p_State.Armour.Crew[p_PlayerId] == true
end

function Armour:KitName()
	return KIT
end

---RealityMod's answer to a key claim (it can come while the claim is still being sent).
function Armour:OnResult(p_State, p_What, p_Ok, p_Text)
	if p_What == 'claim' and p_State.Armour ~= nil then
		p_State.Armour.Claimed, p_State.Armour.Refused = p_Ok == true, p_Ok ~= true
	end
	_Log(p_State, string.format('armour %s: %s %s', tostring(p_What), p_Ok and 'ok' or 'no', tostring(p_Text)))
end

---Done with the vehicle: the key goes back, the squad fights on foot.
function Armour:_End(p_State, p_PlayerId, p_Now)
	if p_State.Armour.Claimed and p_PlayerId ~= nil then Events:Dispatch('RMCommander:ReleaseVehicle', p_PlayerId) end
	p_State.Armour = nil
	p_State.ArmourBlockedUntil = p_Now + REST
	p_State.LeaderCmd, p_State.GatherSince, p_State.Placed = nil, nil, {}
	if p_State.Phase == 'move' or p_State.Phase == 'engage' then p_State.Phase = 'gather' end
end

---The squad is gone, or its bots got other orders.
function Armour:Drop(p_State, p_PlayerId, p_Now)
	if p_State.Armour ~= nil then self:_End(p_State, p_PlayerId, p_Now) end
end

---A vehicle to crew, and its key? Starts it.
function Armour:_Start(p_State, p_Name, p_Leader, p_Alive, p_Now)
	if p_Now < (p_State.ArmourBlockedUntil or 0) or p_Now - (p_State.ArmourChecked or -1000.0) < FIND_EVERY then return false end
	if p_State.Contact ~= nil or p_State.Ride ~= nil or #p_Alive < 2 then return false end
	p_State.ArmourChecked = p_Now
	local s_Pos = m_Bots:Pos(p_Leader)
	local s_Vehicle, s_Distance = self:_Find(p_State, p_Name, s_Pos, p_Now)
	if s_Vehicle == nil then return false end
	-- the last ones: the first in the squad is its medic
	local s_Crew, s_Count = { [p_Leader.id] = true }, 1
	for l_Index = #p_Alive, 1, -1 do
		if s_Count < math.min(CREW, s_Vehicle.entryCount) and not s_Crew[p_Alive[l_Index].id] then
			s_Crew[p_Alive[l_Index].id], s_Count = true, s_Count + 1
		end
	end
	p_State.Armour = { Name = p_Name, Vehicle = s_Vehicle, Id = s_Vehicle.instanceId, Crew = s_Crew, Stage = 'claim', Since = p_Now,
		KitAt = {}, Walked = {}, Tried = {}, Fails = 0, Near = STANDOFF }
	_Log(p_State, string.format('%d of the squad to crew the %s %d m away', s_Count, p_Name, math.floor(s_Distance)))
	Events:Dispatch('RMCommander:ClaimVehicle', p_Leader.id, p_Name)
	return self:_Claim(p_State, p_State.Armour, s_Pos, p_Now)
end

---Waits for RealityMod's answer; the squad goes on as before meanwhile.
function Armour:_Claim(p_State, p_Armour, p_Pos, p_Now)
	if p_Armour.Claimed then
		p_Armour.Stage, p_Armour.Since = 'mount', p_Now
		p_State.Care = nil
		_Report(p_State, 'mount', 'crew for ' .. p_Armour.Name, p_Pos)
		return true
	elseif p_Armour.Refused or p_Now - p_Armour.Since > CLAIM_WAIT then
		p_State.Armour = nil
		p_State.ArmourBlockedUntil = p_Now + CLAIM_RETRY
	end
	return false
end

function Armour:_Mount(p_State, p_Armour, p_Crew, p_Kit, p_Here, p_Now)
	local s_Driver, s_Aboard, s_Coming = nil, 0, false
	for _, l_Bot in ipairs(p_Crew) do
		local s_In, s_Seat = _Aboard(p_Armour, l_Bot)
		s_Coming = s_Coming or not s_In and m_Bots:Flat(m_Bots:Pos(l_Bot), p_Here) < MOUNT_NEAR
		if s_In then
			s_Aboard = s_Aboard + 1
			if s_Seat == 0 then s_Driver = l_Bot end
		else
			local s_Dressed = p_Kit(l_Bot):find(KIT, 1, true) ~= nil
			if not s_Dressed and p_Now - (p_Armour.KitAt[l_Bot.id] or -1000.0) >= KIT_RETRY then
				p_Armour.KitAt[l_Bot.id] = p_Now
				Events:Dispatch('RMCommander:ChangeKit', l_Bot.id, KIT)
			end
			if m_Bots:Flat(m_Bots:Pos(l_Bot), p_Here) >= GET_IN then
				if p_Now - (p_Armour.Walked[l_Bot.id] or -1000.0) > WALK_EVERY then
					p_Armour.Walked[l_Bot.id] = p_Now
					m_Bots:Walk(p_State, l_Bot, p_Here:Clone())
				end
			elseif s_Dressed and p_Now - (p_Armour.Tried[l_Bot.id] or -1000.0) >= ENTER_EVERY then
				p_Armour.Tried[l_Bot.id] = p_Now
				m_Bots:Enter(p_State, l_Bot, p_Armour.Id)
			end
		end
	end
	if s_Driver ~= nil then
		p_Armour.DriverSince = p_Armour.DriverSince or p_Now
		if s_Aboard < #p_Crew and p_Now - p_Armour.DriverSince <= (s_Coming and MOUNT_LONG or MOUNT_WAIT) then return end
		if s_Aboard < 2 then
			-- the others are dead or far: they come back at the base the vehicle stands in
			if p_Now - p_Armour.DriverSince <= MOUNT_ALONE then return end
			_Log(p_State, 'nobody came to man the ' .. p_Armour.Name .. ', on foot')
			p_Armour.Stage, p_Armour.Broken = 'leave', true
			return
		end
		p_Armour.Stage = 'drive'
		_Log(p_State, string.format('the %s rolls with a crew of %d', p_Armour.Name, s_Aboard))
	elseif p_Now - p_Armour.Since > MOUNT_TIMEOUT then
		_Log(p_State, 'nobody at the wheel of the ' .. p_Armour.Name .. ', on foot')
		p_Armour.Stage, p_Armour.Broken = 'leave', true
	end
end

---Does one of the crew have a target?
local function _Fights(p_Crew)
	for _, l_Bot in ipairs(p_Crew) do
		local s_Row = m_Bots:State(l_Bot)
		if s_Row ~= nil and (tonumber(s_Row.s) or 0) ~= 0 then return true end
	end
	return false
end

---Tells the commander, once per objective, that this vehicle is of no use there (CommanderAI: 'no-road').
local function _NoRoad(p_State, p_Armour, p_Here, p_Left)
	if p_Armour.Told then return end
	p_Armour.Told = true
	_Log(p_State, string.format('the %s is of no use here, its road ends %d m short', p_Armour.Name, math.floor(p_Left)))
	_Report(p_State, 'no-road', string.format('the %s gets no nearer than %d m', p_Armour.Name, math.floor(p_Left)), p_Here)
end

---The driver's way to the stand-off, again when the objective moved, and closer when there is nobody to fire at.
function Armour:_Drive(p_State, p_Armour, p_Driver, p_Crew, p_Here, p_Target, p_Now)
	if p_Armour.Target ~= nil and m_Bots:Flat(p_Armour.Target, p_Target) > RETARGET then
		p_Armour.Stage, p_Armour.Command, p_Armour.Fails, p_Armour.RetryAt = 'drive', nil, 0, nil
		p_Armour.Near, p_Armour.NoCloser, p_Armour.Told = STANDOFF, nil, nil
	end
	if p_Armour.Stage == 'overwatch' then
		if _Fights(p_Crew) then p_Armour.Since = p_Now end
		local s_Away = m_Bots:Flat(p_Here, p_Target)
		if p_Armour.NoCloser and s_Away > STANDOFF + STEP and p_Now - p_Armour.Since >= IDLE then _NoRoad(p_State, p_Armour, p_Here, s_Away) end
		if p_Armour.NoCloser or p_Armour.Near <= CLOSEST or p_Now - p_Armour.Since < IDLE then return end
		p_Armour.Near = math.max(CLOSEST, math.min(p_Armour.Near, m_Bots:Flat(p_Here, p_Target)) - STEP)
		p_Armour.Stage, p_Armour.Command, p_Armour.Fails, p_Armour.RetryAt = 'drive', nil, 0, nil
		_Log(p_State, string.format('nobody to fire at, the %s goes to %d m', p_Armour.Name, math.floor(p_Armour.Near)))
	end
	if p_Armour.Command == nil then
		if p_Now < (p_Armour.RetryAt or 0) then return end
		p_Armour.Target = p_Target
		p_Armour.Command = m_Bots:Drive(p_State, p_Driver, p_Target, p_Armour.Near)
		return
	end
	local s_Status, s_Note = m_Bots:Status(p_Armour.Command)
	local s_Ends = tonumber(tostring(s_Note):match('ends (%d+) m from the objective'))
	if s_Ends ~= nil and s_Ends > NO_USE then _NoRoad(p_State, p_Armour, p_Here, s_Ends) end
	if s_Status ~= 'done' and s_Status ~= 'failed' then return end
	local s_Left = m_Bots:Flat(p_Here, p_Target)
	p_Armour.Fails = s_Status == 'failed' and p_Armour.Fails + 1 or 0
	if s_Status == 'done' or (p_Armour.Fails >= DRIVE_TRIES and s_Left <= FIGHT_FROM) then
		p_Armour.Stage, p_Armour.Since = 'overwatch', p_Now
		p_Armour.NoCloser = s_Status == 'failed' or nil
		_Log(p_State, string.format('the %s stands %d m from the objective (%s)', p_Armour.Name, math.floor(s_Left), tostring(s_Note)))
		_Report(p_State, 'overwatch', p_Armour.Name .. ' in position', p_Here)
	elseif p_Armour.Fails >= DRIVE_TRIES then
		_Log(p_State, string.format('the %s gets no nearer than %d m (%s), the crew gets out', p_Armour.Name, math.floor(s_Left), tostring(s_Note)))
		_NoRoad(p_State, p_Armour, p_Here, s_Left)
		p_Armour.Stage, p_Armour.Broken = 'leave', true
	else
		p_Armour.Command, p_Armour.RetryAt = nil, p_Now + DRIVE_RETRY
	end
end

---Everybody out, the driver last. true while it lasts.
function Armour:_Leave(p_State, p_Armour, p_Alive, p_Now)
	local s_Driver, s_Passenger = nil, nil
	for _, l_Bot in ipairs(p_Alive) do
		local s_In, s_Seat = _Aboard(p_Armour, l_Bot)
		if s_In and s_Seat == 0 then s_Driver = l_Bot elseif s_In then s_Passenger = s_Passenger or l_Bot end
	end
	if p_Armour.HaltSince == nil then
		p_Armour.HaltSince = p_Now
		if s_Driver ~= nil then m_Bots:Hold(p_State, s_Driver) end
	end
	local s_Ok, s_Speed = pcall(function()
		local s_Velocity = PhysicsEntity(p_Armour.Vehicle).velocity
		return math.sqrt(s_Velocity.x ^ 2 + s_Velocity.z ^ 2)
	end)
	if s_Driver ~= nil and not (s_Ok and s_Speed < 1.0) and p_Now - p_Armour.HaltSince <= HALT_MAX then return true end
	local s_Next = s_Passenger or s_Driver
	if s_Next ~= nil then
		m_Bots:Exit(p_State, s_Next)
		return true
	end
	if p_Armour.Broken then self.m_Avoid[p_Armour.Id] = p_Now + AVOID end
	_Report(p_State, 'dismount', 'crew on foot', m_Bots:Pos(p_Alive[1]))
	self:_End(p_State, p_Alive[1].id, p_Now)
	return false
end

---One squad, every tick. true: it crews a vehicle (all its bots have their orders).
---@param p_Objective table|nil
---@param p_Target Vec3
---@param p_Kit fun(p_Bot: Player): string the kit RealityMod says it wears
function Armour:Update(p_State, p_Objective, p_Leader, p_Alive, p_Target, p_Kit, p_Now)
	local s_Armour = p_State.Armour
	local s_Name = p_Objective ~= nil and p_Objective.armour or nil
	if s_Armour == nil then return s_Name ~= nil and self:_Start(p_State, s_Name, p_Leader, p_Alive, p_Now) end
	local s_Ok, s_Here = pcall(function() return s_Armour.Vehicle.transform.trans:Clone() end)
	if not s_Ok then
		_Log(p_State, 'the ' .. s_Armour.Name .. ' is gone')
		self:_End(p_State, p_Leader.id, p_Now)
		return false
	end
	if s_Armour.Stage == 'claim' then return self:_Claim(p_State, s_Armour, m_Bots:Pos(p_Leader), p_Now) end
	local s_Crew, s_Driver = {}, nil
	for _, l_Bot in ipairs(p_Alive) do
		if s_Armour.Crew[l_Bot.id] then
			s_Crew[#s_Crew + 1] = l_Bot
			local s_In, s_Seat = _Aboard(s_Armour, l_Bot)
			if s_In and s_Seat == 0 then s_Driver = l_Bot end
		end
	end
	if #s_Crew == 0 then
		_Log(p_State, 'the crew of the ' .. s_Armour.Name .. ' is dead')
		self:_End(p_State, p_Leader.id, p_Now)
		return false
	end
	if s_Armour.Stage ~= 'leave' and s_Name ~= s_Armour.Name then s_Armour.Stage = 'leave' end
	if (s_Armour.Stage == 'drive' or s_Armour.Stage == 'overwatch') and s_Driver == nil then
		_Log(p_State, 'nobody at the wheel of the ' .. s_Armour.Name .. ' any more')
		s_Armour.Stage = 'leave'
	end
	if s_Armour.Stage == 'leave' then return self:_Leave(p_State, s_Armour, p_Alive, p_Now) end
	if s_Armour.Stage == 'mount' then
		self:_Mount(p_State, s_Armour, s_Crew, p_Kit, s_Here, p_Now)
	else
		self:_Drive(p_State, s_Armour, s_Driver, s_Crew, s_Here, p_Target, p_Now)
	end
	-- the others, and a crew member that lost its seat: on foot to the objective
	local s_Index = 0
	for _, l_Bot in ipairs(p_Alive) do
		if (s_Armour.Stage ~= 'mount' or not s_Armour.Crew[l_Bot.id]) and not _Aboard(s_Armour, l_Bot) then
			s_Index = s_Index + 1
			local s_Cmd = p_State.Cmd[l_Bot.id]
			if s_Cmd == nil or s_Cmd.Kind ~= 'move' or s_Cmd.Target == nil or m_Bots:Flat(s_Cmd.Target, p_Target) > RETARGET + ESCORT_RING then
				local s_Angle = s_Index / 4 * 2 * math.pi
				m_Bots:Walk(p_State, l_Bot, Vec3(p_Target.x + math.cos(s_Angle) * ESCORT_RING, p_Target.y, p_Target.z + math.sin(s_Angle) * ESCORT_RING))
			end
		end
	end
	return true
end

return Armour()
