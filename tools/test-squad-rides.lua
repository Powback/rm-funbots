-- Deterministic test for SquadAI/Rides through the loaded SquadLeaderAI, against a fake engine: a far objective and a
-- transport near -> the leader takes the wheel, the squad gets in, drives, and gets out one per tick, the driver last.
--   tools/lua54 tools/test-squad-rides.lua   (vu-devenv: ./dev lua run tools/test-squad-rides.lua)
local HERE = arg and arg[0] and arg[0]:match('^(.*)/tools/[^/]+$') or '.'
function class(p_Name)
	local c = {}
	c.__index = c
	return setmetatable(c, { __call = function(cls, ...) local o = setmetatable({}, cls); if o.__init then o:__init(...) end; return o end })
end
local subs, sent = {}, {}
Events = {
	Subscribe = function(_, name, obj, fn)
		subs[name] = subs[name] or {}
		table.insert(subs[name], function(...) return fn(obj, ...) end)
	end,
	Dispatch = function(_, name, ...) sent[#sent + 1] = { name = name, args = { ... } } end,
}
local function fire(name, ...) for _, f in ipairs(subs[name] or {}) do f(...) end end
UpdatePass = { UpdatePass_PostFrame = 1 }
RayCastFlags = { DontCheckWater = 1, DontCheckCharacter = 2, DontCheckRagdoll = 4 }
RaycastManager = { CollisionRaycast = function() return {} end }
local function V(x, y, z)
	return setmetatable({ x = x, y = y, z = z }, { __index = {
		Distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end,
		Clone = function(a) return V(a.x, a.y, a.z) end } })
end
Vec3 = V
local players = {}
local function player(id, team, squad, x, z, bot, leader)
	local p = { id = id, name = 'P' .. id, teamId = team, squadId = squad, onlineId = bot and 0 or 1000 + id,
		isSquadLeader = leader or false }
	p.soldier = { isAlive = true, health = 100, worldTransform = { trans = V(x, 0, z), forward = V(1, 0, 0) } }
	p.SetSquadLeader = function(self, on) self.isSquadLeader = on end
	players[#players + 1] = p
	return p
end
SharedUtils = { GetLevelName = function() return 'Levels/XP1_001/XP1_001' end }
PlayerManager = {
	GetPlayers = function() return players end,
	GetPlayerById = function(_, id) for _, p in ipairs(players) do if p.id == id then return p end end end,
	GetPlayersBySquad = function(_, t, s) local o = {} for _, p in ipairs(players) do if p.teamId == t and p.squadId == s then o[#o + 1] = p end end return o end,
	GetPlayersByTeam = function(_, t) local o = {} for _, p in ipairs(players) do if p.teamId == t then o[#o + 1] = p end end return o end,
}
local loaded = {}
function require(name)
	if loaded[name] == nil then loaded[name] = dofile(HERE .. '/ext/Server/' .. name .. '.lua') end
	return loaded[name]
end
local quiet = print
print = function() end
local Bots = require('SquadAI/Bots')
local SL = require('SquadAI/SquadLeaderAI')
local logged = {}
print = function(p_Line) logged[#logged + 1] = p_Line end
local entities = {}
EntityManager = { GetIterator = function() local i = 0; return { Next = function() i = i + 1; return entities[i] end } end }
ControllableEntity = function(e) return e end
VehicleEntityData = function(d) return d end
PhysicsEntity = function(e) return e end
local function check(cond, what) if not cond then error('FAIL: ' .. what .. '\n' .. tostring(logged[#logged]), 2) end end
local function vehicle(id, x, z, kind)
	local v = { instanceId = id, entryCount = 4, transform = { trans = V(x, 0, z) }, velocity = V(0, 0, 0), seats = {},
		data = { controllableType = 'Vehicles/' .. kind .. '/' .. kind } }
	v.GetPlayerInEntry = function(self, seat) return self.seats[seat] end
	v.Is = function() return false end
	entities[#entities + 1] = v
	return v
end
-- fun-bots' side: moves end where they were sent, enter takes the first free seat, exit frees it, a drive waits for finish()
local done, exits, full = 0, {}, 4
local driving = nil
local function carry()
	for i = done + 1, #sent do
		local c = sent[i].name == 'FunBots:Command' and sent[i].args[1]
		local p = c and PlayerManager:GetPlayerById(c.targetId)
		if c and c.kind == 'move' and c.x < 100 then p.soldier.worldTransform.trans = V(c.x, 0, c.z)
		elseif c and c.kind == 'enter' then
			for _, v in ipairs(entities) do
				if v.instanceId == c.vehicle then
					for seat = 0, full - 1 do
						if v.seats[seat] == nil then v.seats[seat] = p; p.controlledControllable, p.controlledEntryId = v, seat break end
					end
				end
			end
		elseif c and c.kind == 'exit' then
			exits[#exits + 1] = c.targetId
			p.controlledControllable.seats[p.controlledEntryId] = nil
			p.controlledControllable = nil
		elseif c and c.kind == 'drive' then driving = c end
	end
	done = #sent
end
local function tick(seconds)
	for _ = 1, math.floor(seconds / 0.1 + 0.5) do fire('UpdateManager:Update', 0.1, 1); carry() end
end
local function logs(text)
	local n = 0
	for _, l in ipairs(logged) do if l:find(text, 1, true) then n = n + 1 end end
	return n
end
player(1, 1, 1, 0, 0, true, true); player(2, 1, 1, 2, 0, true); player(3, 1, 1, 3, 0, true); player(4, 1, 1, 4, 0, true); player(5, 1, 1, 5, 0, true)
vehicle(6, 10, 0, 'T90')
local truck = vehicle(7, -120, 0, 'HumveeArmored')
-- 120 m back for a way of 300 m: walked
SL:SetObjective(1, 1, { kind = 'attack', x = 300, y = 0, z = 0, ref = 'A', orderId = 5 })
tick(2)
check(logs('mounting') == 0, 'the walk to the vehicle eats what the ride saves')
truck.transform.trans = V(30, 0, 0)

-- 250 m: on foot
SL:SetObjective(1, 1, { kind = 'attack', x = 250, y = 0, z = 0, ref = 'A', orderId = 6 })
tick(2)
check(logs('mounting') == 0, 'a short way is walked')
-- fun-bots' own AI put the leader into a parked vehicle before there were orders: out, and on foot
truck.seats[0], players[1].controlledControllable, players[1].controlledEntryId = players[1], truck, 0
tick(1)
check(#exits == 1 and exits[1] == 1 and truck.seats[0] == nil and logs('sits in a vehicle without a ride') == 1, 'no ride: the leader gets out')
exits = {}
-- 900 m: the Humvee, not the tank next to the squad; four seats for five
SL:SetObjective(1, 1, { kind = 'attack', x = 900, y = 0, z = 0, ref = 'B', orderId = 7 })
tick(12)
check(logs('mounting a vehicle') == 1, 'a far objective: a transport')
check(truck.seats[0] and truck.seats[0].id == 1, 'the leader has the wheel')
check(truck.seats[3] ~= nil, 'the vehicle is full')
check(driving == nil, 'waits for the fifth')
sent, done = {}, 0
tick(16)
check(driving ~= nil and driving.targetId == 1 and driving.x == 900 and logs('rolling with 4 aboard of 5') == 1, 'rolls with four')
local walks = 0
for _, e in ipairs(sent) do local c = e.args[1]; if e.name == 'FunBots:Command' and c.targetId == 5 and c.kind == 'move' and c.x == 900 then walks = walks + 1 end end
check(walks == 1, 'the fifth walks, told once')
check(#exits == 0, 'nobody gets out on the way')
-- arrived: halt, one passenger per tick, the driver last
truck.transform.trans = V(850, 0, 0)
for i = 1, 4 do players[i].soldier.worldTransform.trans = V(850, 0, i) end
fire('FunBots:CommandStatus', driving.id, 'done', '50 m from the point')
truck.velocity = V(8, 0, 0)
tick(3)
check(#exits == 0, 'nobody out of a rolling vehicle')
truck.velocity = V(0, 0, 0)
tick(1)
check(#exits >= 1 and #exits <= 2, 'one per tick, not all at once: ' .. #exits)
tick(2)
check(#exits == 4 and exits[4] == 1, 'the driver last')
check(logs('arrived, dismounting 50 m from the objective') == 1)
sent, done = {}, 0
tick(23) -- the fifth is 850 m back: the squad waits 20 s
local onward = false
for _, e in ipairs(sent) do local c = e.args[1]; if e.name == 'FunBots:Command' and c.targetId == 1 and c.kind == 'move' and c.x == 900 then onward = true end end
check(onward, 'on foot from there')

-- two squads, one vehicle, the same tick: the second one walks
player(11, 1, 2, 850, 5, true, true); player(12, 1, 2, 851, 5, true)
player(21, 1, 3, 850, 9, true, true); player(22, 1, 3, 851, 9, true)
truck.transform.trans = V(870, 0, 0)
local before = logs('mounting a vehicle')
SL:SetObjective(1, 2, { kind = 'attack', x = 1700, y = 0, z = 0, ref = 'C', orderId = 8 })
SL:SetObjective(1, 3, { kind = 'attack', x = 1700, y = 0, z = 0, ref = 'C', orderId = 9 })
tick(1)
check(logs('mounting a vehicle') == before + 1, 'one vehicle, one squad')
players[6].controlledControllable = truck
check(Bots:Pos(players[6]).x == 870, 'in a vehicle a bot is where the vehicle is')
players[6].controlledControllable = nil
for i = 9, 6, -1 do players[i].soldier.isAlive = false; table.remove(players, i) end
truck.seats = {}
for i, l in ipairs(logged) do if l:find('squad 1/[23]:') then logged[i] = '' end end

-- the driver dies on the way: everybody out; the squad order 'hold' ends a ride too; a vehicle without a route is left alone
for i = 1, 5 do players[i].soldier.worldTransform.trans = V(i, 0, 0) end
truck.transform.trans = V(20, 0, 0)
tick(130)
check(logs('rolling with') == 2, 'a second ride')
players[1].soldier.isAlive = false
truck.seats[0], exits = nil, {}
players[1].controlledControllable = nil
tick(4)
check(#exits == 3 and logs('the driver died') == 1, 'driver dead: the passengers get out')
players[1].soldier.isAlive = true
driving = nil
tick(150)
check(driving ~= nil, 'a third ride')
fire('FunBots:CommandStatus', driving.id, 'failed', 'no route over the vehicle mesh')
tick(5)
check(logs('no vehicle route') == 1)
tick(200)
check(logs('mounting a vehicle') == 3, 'that vehicle is left alone for a while')
-- stuck: left alone until somebody moved it; and where the drivable ground ends far short of the objective they walk
driving = nil
tick(300)
check(driving ~= nil and logs('mounting a vehicle') == 4, 'a fourth ride')
fire('FunBots:CommandStatus', driving.id, 'failed', 'stuck at (20, 0, 0), 880 m from the point')
tick(600)
check(logs('mounting a vehicle') == 4, 'a stuck vehicle is no ride')
truck.transform.trans = V(40, 0, 0)
driving = nil
tick(60)
check(driving ~= nil and logs('mounting a vehicle') == 5, 'moved: a ride again')
fire('FunBots:CommandStatus', driving.id, 'failed', 'the drivable ground ends 790 m from the objective, only 60 m closer than here')
tick(700)
check(logs('mounting a vehicle') == 5, 'a ride that ends far short is no ride')
-- the first answer says it: 130 m nearer is no ride, everybody out before it rolls
SL:SetObjective(1, 1, { kind = 'attack', x = 150, y = 0, z = 900, ref = 'D', orderId = 12 })
driving, exits = nil, {}
tick(200)
check(driving ~= nil and logs('mounting a vehicle') == 6, 'a ride to another place')
fire('FunBots:CommandStatus', driving.id, 'executing', '130 m of driving ends 770 m from the objective')
tick(10)
check(logs('no ride after all') == 1 and #exits == 4 and truck.seats[0] == nil, 'out again: ' .. #exits)
for _, l in ipairs(logged) do check(not l:find('ERROR', 1, true), l) end
print = quiet
print("PASS: transports only, the leader's wheel first, waits 15 s, no seat = walks, halt, out one per tick with the driver last, driver dead, no route")
