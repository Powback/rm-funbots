-- Deterministic tests for the ride code: transport selection by name, wreck costs, narrow passages (the vehicle
-- route itself is fun-bots' BotCommands:RouteVehicle, tested there in tools/test-vehicle-route.lua). Run with a Lua 5.4 runner (vu-devenv tools/lua54):
--   tools/lua54 tools/test-rides.lua        (luajit cannot parse the 5.3 operators these files use)
local HERE = arg and arg[0] and arg[0]:match('^(.*)/tools/[^/]+$') or '.'

-- VEXT environment stubs: enough to load the modules without the engine
function class(p_Name)
	local c = {}
	c.__index = c
	return setmetatable(c, { __call = function(cls, ...) local o = setmetatable({}, cls); if o.__init then o:__init(...) end; return o end })
end
Logger = function() return { Write = function() end, Warning = function() end, Error = function() end } end
Events = { Subscribe = function() end, Dispatch = function() end }
NetEvents = Events
UpdatePass = { UpdatePass_PostFrame = 1 }
BotMoveSpeeds = { Sprint = 4, Normal = 3 }
VehicleTypes, VehicleTerrains, VehicleData = { LightVehicle = 1 }, { Land = 1 }, {}
Vec3 = function(x, y, z)
	return { x = x, y = y, z = z,
		Distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end,
		Clone = function(a) return Vec3(a.x, a.y, a.z) end }
end
package.preload['BotManager'] = function() return {} end
package.preload['BotSpawner'] = function() return {} end
package.preload['__shared/Utilities'] = function() return { GetTime = function() return 0 end } end
package.preload['PluginManager'] = function() return {} end
package.preload['Vehicles'] = function() return { GetVehicleByEntity = function() return nil end, GetVehicleNameOfEntity = function(_, e) return e.name end } end

-- the vehicle mesh: three points on a line, the last in another part; routes are the pair, corners one bend
local MESH = { Points = { { X = 0, Y = 160, Z = 0 }, { X = 200, Y = 160, Z = 0 }, { X = 400, Y = 160, Z = 0 }, { X = 140, Y = 160, Z = 0 } }, Part = { 1, 1, 2, 1 } }
local nav = {
	GetVehicleMesh = function() return MESH end,
	Closest = function(_, mesh, pos, _, range)
		local best, bd = nil, (range or math.huge) ^ 2
		for i, p in ipairs(mesh.Points) do
			local d = (p.X - pos.x) ^ 2 + (p.Z - pos.z) ^ 2
			if d <= bd then best, bd = i, d end
		end
		return best
	end,
	Route = function(_, _, a, b) return { a, b } end,
	VehicleClassBit = function() return nil end,
	ClassParts = function(_, mesh) return mesh.Part end,
	PointsAround = function(_, mesh, pos, range)
		local out = {}
		for i, p in ipairs(mesh.Points) do if (p.X - pos.x) ^ 2 + (p.Z - pos.z) ^ 2 <= range * range then out[#out + 1] = i end end
		return out
	end,
	Positions = function(_, mesh, route) local b = mesh.Points[route[#route]]; return { { Position = Vec3(-10, 160, 0) }, { Position = Vec3(b.X, b.Y, b.Z) } } end,
}
package.preload['NavZones'] = function() return nav end
g_CommanderExecutor, g_SquadLeaderAI = {}, {} -- skip the constructors
dofile(HERE .. '/ext/Server/SquadAI/legacy/SquadLeaderAI.lua')

-- transport names: RealityMod's transports yes, armour and air no
local isT = SquadLeaderAI._IsTransportName
assert(isT('Vehicles/HumveeArmored/HumveeArmored') and isT('Vehicles/GAZ-3937_Vodnik/GAZ-3937_Vodnik') and isT('Vehicles/MTVR/MTVR_Transport'))
assert(not isT('Vehicles/LAV25/LAV25') and not isT('Vehicles/T90/T90') and not isT('Vehicles/M1A2/M1A2') and not isT('Vehicles/BTR90/BTR90'))
assert(not isT('Vehicles/AH1Z/AH1Z') and not isT(nil) and not isT(''))
MESH.Points[5], MESH.Part[5] = nil, nil
-- the wreck costs work on a fresh SquadLeaderAI (attempt 60: m_Wrecks declared after WreckDanger was a nil global and
-- every vehicle route raised; 12397 caught errors, no ride rolled)
assert(SquadLeaderAI.WreckDanger(nil, MESH) == nil, 'no wrecks: no danger table')
-- narrow passages: the first vehicle claims the narrow edge ahead, the second parks its route and waits, then drives
-- on once the first is past (claim released) or its claim went stale
do
	local commands = {}
	g_CommanderExecutor.CommandBot = function(_, b, tag, pts) commands[#commands + 1] = { b = b, tag = tag, n = #pts }; b._FollowWayPoints = pts; b._RemoteWalk = { CommandId = 'sl:' .. tag } end
	local function route() return { { Position = Vec3(0, 0, 10) }, { Position = Vec3(0, 0, 20), Narrow = 7 }, { Position = Vec3(0, 0, 40), Narrow = 7 }, { Position = Vec3(0, 0, 60) } } end
	local va, vb = { instanceId = 1 }, { instanceId = 2 }
	local la = { m_Player = { id = 1 }, _FollowWayPoints = route() }
	local lb = { m_Player = { id = 2 }, _FollowWayPoints = route() }
	local ra, rb = { Commands = {} }, { Commands = {} }
	local st = { Team = 2, Squad = 1 }
	local ai = setmetatable({}, SquadLeaderAI)
	assert(ai:_NarrowPassage(st, ra, la, va, Vec3(0, 0, 0), 100) == false, 'first vehicle claims and drives')
	assert(ai:_NarrowPassage(st, rb, lb, vb, Vec3(0, 0, 5), 100.5) == true, 'second vehicle waits')
	assert(rb.Held ~= nil and #rb.Held == 4 and commands[#commands].tag == 'wait', 'route parked')
	-- the first drives past the narrow edge: its points ahead no longer carry it, the claim is released
	la._FollowWayPoints = { { Position = Vec3(0, 0, 60) } }
	ai:_NarrowPassage(st, ra, la, va, Vec3(0, 0, 50), 110)
	assert(ai:_NarrowPassage(st, rb, lb, vb, Vec3(0, 0, 5), 110.5) == false, 'free: the second drives on')
	assert(rb.Held == nil and commands[#commands].tag == 'ride' and commands[#commands].n == 4, 'parked route resumed')
	-- a claim nobody refreshes lapses: vehicle 1 approaches again, vehicle 2 holds; 6 s later vehicle 1 may go
	ai:_NarrowPassage(st, rb, lb, vb, Vec3(0, 0, 8), 119.9) -- vehicle 2 refreshes its claim
	assert(ai:_NarrowPassage(st, ra, { m_Player = { id = 1 }, _FollowWayPoints = route() }, va, Vec3(0, 0, 0), 120) == true, 'held by 2 now')
	assert(ai:_NarrowPassage(st, ra, { m_Player = { id = 1 }, _FollowWayPoints = route() }, va, Vec3(0, 0, 0), 126.6) == false, 'stale claim lapses')
end
print('PASS: transport names, wreck costs, narrow passages')
