-- Rides: a squad with a long way to its objective takes a transport. Ported from SquadAI/legacy/SquadLeaderAI.lua onto
-- fun-bots' cross-mod API (FunBots:Command enter / drive / exit: fun-bots does the vehicle route, stuck vehicles,
-- narrow passages and wrecks); who sits where comes from the engine.
--
--   mount    the squad walks to the vehicle, the leader takes the wheel first, then the others get in
--   ride     the leader drives to the drivable ground nearest to the objective; who found no seat walks there
--   halt     the vehicle stops, then
--   exit     the passengers get out one per tick, the driver last (all seats emptied in one tick on a rolling vehicle
--            crashed VeniceEXT once); the squad gathers and goes on on foot
--
-- Transports only: RealityMod keeps armour for Crewman kits and throws anybody else out.

local LOG = '[SquadLeaderAI] '
local m_Bots = require('SquadAI/Bots')

local RIDE_MIN_DISTANCE = 280.0 -- metres: farther objectives are worth a vehicle
local VEHICLE_RANGE = 160.0     -- metres: a transport this close to the leader is taken
local VEHICLE_ENEMY = 80.0      -- metres: no enemy this close to it
local CHECK_EVERY = 10.0        -- seconds between two looks for a transport
local GET_IN = 6.0              -- metres from the vehicle: get in
local WALK_EVERY = 8.0          -- seconds between routes to the vehicle
local ENTER_EVERY = 2.0         -- seconds between tries to get in
local AT_HAND = 40.0            -- metres: a transport this close is taken whatever the way
local RIDE_GAIN = 200.0         -- metres the ride has to save after the walk to the vehicle and as much back
local MOUNT_TIMEOUT = 45.0      -- seconds for the leader to take the wheel...
local MOUNT_PER_METRE = 0.6     -- ...more of them from far away: a straight line of 140 m was a walk of a minute and a half
local MOUNT_WAIT = 15.0         -- seconds the driver waits for the others
local HALT_MAX = 6.0            -- seconds until the squad gets out of a vehicle that still rolls
local RETARGET = 20.0           -- metres the objective moved: a new route
local RIDE_RETRY = 120.0        -- seconds after a ride before the squad looks for a vehicle again
local AVOID = 420.0             -- seconds a vehicle that did not work out is left alone
local STUCK_MOVED = 15.0       -- metres: somebody moved a vehicle that was stuck
local STRAY_TRIES = 5         -- times a bot in some vehicle is told to get out before the squad goes on without it
local CLAIM = 120.0             -- seconds a squad's claim on a vehicle holds (renewed while it rides)

-- parts of the blueprint names of RealityMod's transports (its armour and aircraft match none of them)
local TRANSPORTS = { 'humvee', 'hmmwv', 'vodnik', 'gaz', 'truck', 'mtvr', 'ural', 'kamaz', 'technical', 'jeep', 'growler',
	'mrap', 'jackal', 'cougar', 'landrover', 'land_rover', 'wolf', 'dingo', 'eagle', 'iltis', 'vdv', 'pickup', 'skid', 'quad', 'ridgback' }

local Rides = class('Rides')

function Rides:__init()
	self.m_Claims = {} -- vehicle instanceId -> { Key = "team:squad", Until }: four leaders once walked to one Humvee
	self.m_Avoid = {}  -- vehicle instanceId -> { Until, Pos = where it got stuck, or nil }
	self.m_Ends = {}   -- { X, Z, Left }: the drivable ground ends Left metres from the objective at X, Z
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_Claims, p_Self.m_Avoid, p_Self.m_Ends = {}, {}, {} end)
end

local function _Log(p_State, p_Text)
	print(LOG .. string.format('squad %d/%d: %s', p_State.Team, p_State.Squad, p_Text))
end

local function _Report(p_State, p_Kind, p_Text, p_Pos)
	Events:Dispatch('RMCommander:SquadReport', p_State.Team, p_State.Squad, p_Kind, p_Text, p_Pos.x, p_Pos.y, p_Pos.z)
end

---@param p_Type string|nil VehicleEntityData.controllableType ("Vehicles/HumveeArmored/HumveeArmored")
function Rides:IsTransport(p_Type)
	local s_Name = type(p_Type) == 'string' and p_Type:lower():match('[^/]+$') or ''
	for _, l_Part in ipairs(TRANSPORTS) do
		if s_Name:find(l_Part, 1, true) then return true end
	end
	return false
end

---A vehicle that got stuck is no use until somebody moved it: three squads in turn took one that stood against a wall.
function Rides:_Avoided(p_Id, p_Position, p_Now)
	local s_Avoid = self.m_Avoid[p_Id]
	if s_Avoid == nil then return false end
	if s_Avoid.Pos ~= nil and s_Avoid.Pos:Distance(p_Position) < STUCK_MOVED then return true end
	return s_Avoid.Pos == nil and p_Now < s_Avoid.Until
end

---How far from an objective the drivable ground ends, learned from the first drive there (0: not known).
function Rides:_Learn(p_Target, p_Note)
	local s_Left = tonumber(tostring(p_Note):match('ends (%d+) m from the objective'))
	if s_Left == nil then return end
	for _, l_End in ipairs(self.m_Ends) do
		if math.abs(l_End.X - p_Target.x) + math.abs(l_End.Z - p_Target.z) < RETARGET then
			l_End.Left = s_Left
			return
		end
	end
	self.m_Ends[#self.m_Ends + 1] = { X = p_Target.x, Z = p_Target.z, Left = s_Left }
end

function Rides:_Left(p_Target)
	for _, l_End in ipairs(self.m_Ends) do
		if math.abs(l_End.X - p_Target.x) + math.abs(l_End.Z - p_Target.z) < RETARGET then return l_End.Left end
	end
	return 0
end

---The nearest transport with a free wheel and another seat, not another squad's, no enemy near it.
function Rides:_Find(p_State, p_Position, p_Now)
	local s_Key = p_State.Team .. ':' .. p_State.Squad
	local s_Best, s_BestDistance = nil, VEHICLE_RANGE
	local s_Iterator = EntityManager:GetIterator('ServerVehicleEntity')
	local s_Entity = s_Iterator:Next()
	while s_Entity ~= nil do
		pcall(function() -- an entity on its way out has no transform any more
			local s_Vehicle = ControllableEntity(s_Entity)
			local s_Id = s_Vehicle.instanceId
			local s_Distance = s_Vehicle.transform.trans:Distance(p_Position)
			local s_Claim = self.m_Claims[s_Id]
			if s_Distance < s_BestDistance and s_Vehicle.entryCount >= 2 and not self:_Avoided(s_Id, s_Vehicle.transform.trans, p_Now)
				and (s_Claim == nil or s_Claim.Key == s_Key or s_Claim.Until < p_Now)
				and self:IsTransport(VehicleEntityData(s_Vehicle.data).controllableType) and s_Vehicle:GetPlayerInEntry(0) == nil
				and m_Bots:EnemyNear(p_State.Team, s_Vehicle.transform.trans, VEHICLE_ENEMY) == nil then
				s_Best, s_BestDistance = s_Vehicle, s_Distance
			end
		end)
		s_Entity = s_Iterator:Next()
	end
	return s_Best, s_BestDistance
end

---Worth a vehicle, and one near? Starts the ride.
function Rides:_Start(p_State, p_Leader, p_Alive, p_Target, p_Now)
	if (p_State.Phase ~= 'gather' and p_State.Phase ~= 'move') or p_State.Contact ~= nil or #p_Alive < 2 then return false end
	if p_Now < (p_State.RideBlockedUntil or 0) or p_Now - (p_State.RideChecked or -1000.0) < CHECK_EVERY then return false end
	p_State.RideChecked = p_Now
	local s_Pos = m_Bots:Pos(p_Leader)
	local s_Way = m_Bots:Flat(s_Pos, p_Target)
	if s_Way < RIDE_MIN_DISTANCE then return false end
	local s_Vehicle, s_Distance = self:_Find(p_State, s_Pos, p_Now)
	if s_Vehicle == nil or (s_Distance > AT_HAND and s_Way - 2.0 * s_Distance < RIDE_GAIN) then return false end
	local s_Left = self:_Left(p_Target)
	if s_Left > 0 and s_Way - s_Left - 2.0 * s_Distance < RIDE_GAIN then return false end -- it would drop them far short
	p_State.Care = nil
	-- claimed at once: the other squads look for a vehicle in the same tick (eight once chose the same three)
	self.m_Claims[s_Vehicle.instanceId] = { Key = p_State.Team .. ':' .. p_State.Squad, Until = p_Now + CLAIM }
	p_State.Ride = { Vehicle = s_Vehicle, Id = s_Vehicle.instanceId, DriverId = p_Leader.id, Since = p_Now, Stage = 'mount',
		Timeout = math.max(MOUNT_TIMEOUT, 20.0 + MOUNT_PER_METRE * s_Distance), Walked = {}, Tried = {} }
	_Log(p_State, string.format('mounting a vehicle %d m away for the %d m to the objective', math.floor(s_Distance), math.floor(s_Way)))
	_Report(p_State, 'mount', 'mounting up', s_Pos)
	return true
end

local function _Aboard(p_Ride, p_Bot)
	local s_Vehicle, s_Seat = m_Bots:Seat(p_Bot)
	if s_Vehicle == nil then return false end
	local s_Ok, s_Id = pcall(function() return s_Vehicle.instanceId end)
	return s_Ok and s_Id == p_Ride.Id, s_Seat
end

function Rides:_Mount(p_State, p_Ride, p_Driver, p_Alive, p_Here, p_Target, p_Now)
	local s_In, s_Seat = _Aboard(p_Ride, p_Driver)
	local s_Driving = s_In and s_Seat == 0
	local s_Aboard = 0
	for _, l_Bot in ipairs(p_Alive) do
		if _Aboard(p_Ride, l_Bot) then
			s_Aboard = s_Aboard + 1
		elseif m_Bots:Flat(m_Bots:Pos(l_Bot), p_Here) < GET_IN then
			if l_Bot ~= p_Driver and not s_Driving then
				m_Bots:Hold(p_State, l_Bot) -- the wheel is the leader's
			elseif p_Now - (p_Ride.Tried[l_Bot.id] or -1000.0) >= ENTER_EVERY then
				p_Ride.Tried[l_Bot.id] = p_Now
				m_Bots:Enter(p_State, l_Bot, p_Ride.Id)
			end
		elseif p_Now - (p_Ride.Walked[l_Bot.id] or -1000.0) > WALK_EVERY then
			p_Ride.Walked[l_Bot.id] = p_Now
			m_Bots:Walk(p_State, l_Bot, p_Here:Clone())
		end
	end
	if s_Driving then
		p_Ride.DriverSince = p_Ride.DriverSince or p_Now
		if s_Aboard < #p_Alive and p_Now - p_Ride.DriverSince <= MOUNT_WAIT then return end
		p_Ride.Stage = 'ride'
		_Log(p_State, string.format('rolling with %d aboard of %d', s_Aboard, #p_Alive))
	elseif p_Now - p_Ride.Since > p_Ride.Timeout then
		local _, s_Note = m_Bots:Status(p_State.Cmd[p_Driver.id] and p_State.Cmd[p_Driver.id].Id)
		_Log(p_State, string.format('mounting took too long, walking (leader %.0f m from the vehicle, %s)', m_Bots:Flat(m_Bots:Pos(p_Driver), p_Here), tostring(s_Note)))
		self.m_Avoid[p_Ride.Id] = { Until = p_Now + AVOID }
		p_Ride.Stage = 'dismount'
	end
end

function Rides:_Drive(p_State, p_Ride, p_Driver, p_Alive, p_Here, p_Target, p_Now)
	if p_Ride.Drive == nil or m_Bots:Flat(p_Ride.Target, p_Target) > RETARGET then
		p_Ride.Target = p_Target
		p_Ride.Drive = m_Bots:Drive(p_State, p_Driver, p_Target)
	end
	for _, l_Bot in ipairs(p_Alive) do -- no seat, or respawned: on foot
		local s_Cmd = p_State.Cmd[l_Bot.id]
		if l_Bot ~= p_Driver and not _Aboard(p_Ride, l_Bot) and (s_Cmd == nil or s_Cmd.Target ~= p_Ride.Target) then
			m_Bots:Walk(p_State, l_Bot, p_Ride.Target)
		end
	end
	local s_Status, s_Note = m_Bots:Status(p_Ride.Drive)
	self:_Learn(p_Ride.Target, s_Note)
	-- how much nearer it brings them stands in the first answer: two rides of four minutes saved 130 m
	local s_Gain = not p_Ride.Checked and tonumber(tostring(s_Note):match('(%d+) m of driving')) or nil
	if s_Gain ~= nil then
		p_Ride.Checked = true
		if s_Gain < RIDE_GAIN then
			_Log(p_State, string.format('no ride after all, on foot: %s', s_Note))
			p_Ride.Stage = 'dismount'
			return
		end
	end
	if s_Status == 'done' or s_Status == 'failed' then
		local s_What = s_Status == 'done' and 'arrived' or (tostring(s_Note):find('stuck', 1, true) and 'vehicle stuck' or 'no vehicle route')
		_Log(p_State, string.format('%s, dismounting %d m from the objective at (%.0f, %.0f, %.0f) after %d s: %s', s_What, math.floor(m_Bots:Flat(p_Here, p_Target)),
			p_Here.x, p_Here.y, p_Here.z, math.floor(p_Now - p_Ride.Since), tostring(s_Note)))
		if s_Status == 'failed' then
			self.m_Avoid[p_Ride.Id] = { Until = p_Now + AVOID, Pos = s_What == 'vehicle stuck' and p_Here:Clone() or nil }
		end
		p_Ride.Stage = 'dismount'
	end
end

---Everybody out, then on foot. true while it lasts.
function Rides:_Dismount(p_State, p_Ride, p_Alive, p_Here, p_Now)
	local s_Driver, s_Passenger = nil, nil
	for _, l_Bot in ipairs(p_Alive) do
		local s_In, s_Seat = _Aboard(p_Ride, l_Bot)
		if s_In and s_Seat == 0 then s_Driver = l_Bot elseif s_In then s_Passenger = s_Passenger or l_Bot end
	end
	if p_Ride.Stage == 'dismount' then
		p_Ride.Stage, p_Ride.HaltSince = 'halt', p_Now
		if s_Driver ~= nil then m_Bots:Hold(p_State, s_Driver) end
	end
	if p_Ride.Stage == 'halt' then
		local s_Ok, s_Speed = pcall(function()
			local s_Velocity = PhysicsEntity(p_Ride.Vehicle).velocity
			return math.sqrt(s_Velocity.x ^ 2 + s_Velocity.z ^ 2)
		end)
		if s_Driver ~= nil and not (s_Ok and s_Speed < 1.0) and p_Now - p_Ride.HaltSince <= HALT_MAX then return true end
		p_Ride.Stage = 'exit'
	end
	local s_Next = s_Passenger or s_Driver
	if s_Next ~= nil then
		m_Bots:Exit(p_State, s_Next)
		return true
	end
	_Report(p_State, 'dismount', 'dismounted', p_Here or Vec3(0, 0, 0))
	self:_End(p_State, p_Now)
	if p_State.Phase == 'move' or p_State.Phase == 'gather' or p_State.Phase == 'engage' then
		p_State.Phase = 'gather'
		p_State.GatherSince = p_Now
	end
	return false
end

function Rides:_End(p_State, p_Now)
	self.m_Claims[p_State.Ride.Id] = nil
	p_State.Ride = nil
	p_State.RideBlockedUntil = p_Now + RIDE_RETRY
	p_State.LeaderCmd = nil
	p_State.Placed = {}
end

---The squad is gone, or its bots got other orders: nothing more to do for the ride.
function Rides:Drop(p_State, p_Now)
	if p_State.Ride ~= nil then self:_End(p_State, p_Now) end
end

---A bot that sits in a vehicle although the squad has no ride: fun-bots' own AI got in before the squad had orders. The
---squad AI moves it on foot, so it never moved: a leader sat in a parked Humvee and his squad waited for him all round.
---One per tick gets out; true while it lasts.
function Rides:_Strays(p_State, p_Alive, p_Now)
	p_State.Strays = p_State.Strays or {}
	local s_Any = false
	for _, l_Bot in ipairs(p_Alive) do
		local s_Vehicle, s_Seat = m_Bots:Seat(l_Bot)
		local s_Stray = p_State.Strays[l_Bot.id]
		if s_Vehicle == nil then
			p_State.Strays[l_Bot.id] = nil
		elseif s_Stray == nil or (s_Stray.Tries < STRAY_TRIES and p_Now - s_Stray.At >= ENTER_EVERY) then
			if s_Stray == nil then _Log(p_State, string.format('%s sits in a vehicle without a ride (seat %s): out', l_Bot.name, tostring(s_Seat))) end
			p_State.Strays[l_Bot.id] = { Tries = (s_Stray and s_Stray.Tries or 0) + 1, At = p_Now }
			m_Bots:Exit(p_State, l_Bot)
			return true
		elseif s_Stray.Tries < STRAY_TRIES then
			s_Any = true
		end
	end
	return s_Any
end

---One squad, every tick. true: it is mounting, riding or getting out.
---@param p_Target Vec3|nil nil: no objective to drive to (hold, human squad leader): get out
function Rides:Update(p_State, p_Leader, p_Alive, p_Target, p_Now)
	local s_Ride = p_State.Ride
	if s_Ride == nil then
		if p_Target == nil then return false end
		return self:_Strays(p_State, p_Alive, p_Now) or self:_Start(p_State, p_Leader, p_Alive, p_Target, p_Now)
	end
	self.m_Claims[s_Ride.Id] = { Key = p_State.Team .. ':' .. p_State.Squad, Until = p_Now + CLAIM }
	local s_Ok, s_Here = pcall(function() return s_Ride.Vehicle.transform.trans:Clone() end)
	if not s_Ok then -- destroyed
		_Log(p_State, 'the vehicle is gone')
		self:_End(p_State, p_Now)
		return false
	end
	if s_Ride.Stage == 'mount' or s_Ride.Stage == 'ride' then
		local s_Driver = nil
		for _, l_Bot in ipairs(p_Alive) do if l_Bot.id == s_Ride.DriverId then s_Driver = l_Bot end end
		local s_In, s_Seat = false, nil
		if s_Driver ~= nil then s_In, s_Seat = _Aboard(s_Ride, s_Driver) end
		if s_Driver == nil or p_Target == nil or (s_Ride.Stage == 'ride' and not (s_In and s_Seat == 0)) then
			_Log(p_State, string.format('ride ends while %s: %s', s_Ride.Stage == 'mount' and 'mounting' or 'driving',
				p_Target == nil and 'other orders' or (s_Driver == nil and 'the driver died' or 'the driver is out')))
			s_Ride.Stage = 'dismount'
		elseif s_Ride.Stage == 'mount' then
			self:_Mount(p_State, s_Ride, s_Driver, p_Alive, s_Here, p_Target, p_Now)
			return true
		else
			self:_Drive(p_State, s_Ride, s_Driver, p_Alive, s_Here, p_Target, p_Now)
			return true
		end
	end
	return self:_Dismount(p_State, s_Ride, p_Alive, s_Here, p_Now)
end

return Rides()
