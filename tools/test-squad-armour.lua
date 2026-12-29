-- Deterministic test for SquadAI/Armour through the loaded SquadLeaderAI, against a fake engine and a fake RealityMod:
-- the commander's key plan; key, Crewman kit, crew of three gets in, the driver goes to a stand-off, the others walk;
-- a new objective drives on; out one per tick and the key back when infantry again, stuck for good, or destroyed.
--   tools/lua54 tools/test-squad-armour.lua   (vu-devenv: ./dev lua run tools/test-squad-armour.lua)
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
	local v = { instanceId = id, entryCount = 3, transform = { trans = V(x, 0, z) }, velocity = V(0, 0, 0), seats = {},
		data = { controllableType = 'Vehicles/' .. kind .. '/' .. kind, nameSid = kind } }
	v.GetPlayerInEntry = function(self, seat) return self.seats[seat] end
	v.Is = function() return false end
	entities[#entities + 1] = v
	return v
end
-- fun-bots' side: moves end where they were sent, enter takes the first free seat, exit frees it, a drive waits for finish()
local done, exits, full = 0, {}, 4
local late = nil -- a player who is not there yet: he gets no seat
local driving, drives = nil, 0
local function carry()
	for i = done + 1, #sent do
		local c = sent[i].name == 'FunBots:Command' and sent[i].args[1]
		local p = c and PlayerManager:GetPlayerById(c.targetId)
		if c and c.kind == 'move' and c.x < 100 then p.soldier.worldTransform.trans = V(c.x, 0, c.z)
		elseif c and c.kind == 'enter' and c.targetId ~= late then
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
		elseif c and c.kind == 'drive' then driving = c; drives = drives + 1 end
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

-- the commander's plan: tanks first, no aircraft, infantry stays the larger part, a holder keeps its key
local commander = require('SquadAI/CommanderAI')
commander.m_Enabled = false -- the test gives the orders
local plan = commander._ArmourPlan
local keys = { { name = 'AH1Z', squad = 0, icon = 1 }, { name = 'LAV25', squad = 0, icon = 7 }, { name = 'M1A2 Abrams', squad = 0.0, icon = 14.0 } }
check(next(plan(keys, { 1, 2 }, nil)) == nil, 'two squads: no armour')
local p = plan(keys, { 1, 2, 3, 4 }, 4)
check(p[3] == 'M1A2 Abrams' and p[4] == nil and p[2] == nil, 'the last squad but the one with the FOB')
p = plan(keys, { 1, 2, 3, 4, 5, 6 }, nil)
check(p[6] == 'M1A2 Abrams' and p[5] == 'LAV25' and p[4] == nil, 'two crews, the helicopter stays')
p = plan({ { name = 'LAV25', squad = 2, icon = 7 }, { name = 'M1A2 Abrams', squad = 0, icon = 14 } }, { 1, 2, 3 }, nil)
check(p[2] == 'LAV25' and p[3] == nil, 'the holder keeps its key')
p = plan(keys, { 1, 2, 3, 4, 5, 6 }, nil, function(q) return q == 6 and 1 or 7 end)
check(p[5] == 'M1A2 Abrams' and p[4] == 'LAV25' and p[6] == nil, 'no tank for a squad of one')
p = plan(keys, { 1, 2, 3, 4, 5, 6 }, nil, function() return 7 end, function(q, n) return n == 'LAV25' and ({ [2] = 3, [3] = 2, [6] = 1 })[q] or 0 end)
check(p[6] == 'M1A2 Abrams' and p[2] == 'LAV25' and p[5] == nil, 'the squad with men near it')

-- RealityMod's side: keys and kits
local refuse, kits, released, claims = false, {}, 0, 0
local seen = 0
local function rm()
	for i = seen + 1, #sent do
		local n, a = sent[i].name, sent[i].args
		if n == 'RMCommander:ClaimVehicle' then claims = claims + 1; fire('RMCommander:VehicleSquadResult', a[1] + 0.0, 'claim', not refuse, 'key')
		elseif n == 'RMCommander:ReleaseVehicle' then released = released + 1
		elseif n == 'RMCommander:ChangeKit' then kits[a[1]] = a[2] end
	end
	seen = #sent
	fire('RMCommander:RMState', { kits = kits })
end
local function run(seconds) for _ = 1, math.floor(seconds * 2 + 0.5) do tick(0.5); rm() end end
local function reset() sent, done, seen = {}, 0, 0 end
for i = 1, 6 do player(i, 1, 1, i, 0, true, i == 1); kits[i] = 'Rifleman' end
local tank = vehicle(6, 40, 0, 'T90')
vehicle(7, 30, 0, 'LAV25')

-- refused: on foot, no order for a vehicle
refuse = true
SL:SetObjective(1, 1, { kind = 'attack', x = 900, y = 0, z = 0, ref = 'A', orderId = 6, armour = 'T90' })
run(30)
check(claims == 1 and tank.seats[0] == nil and logs('moving out') == 1, 'no key: infantry')
refuse = false
reset()
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(i, 0, 0) end
run(60)
check(claims == 2 and SL:KitFor(1, 1, 1) == 'SquadLeader' and SL:KitFor(6, 1, 1) == 'Crewman' and SL:KitFor(4, 1, 1) == 'Crewman'
	and SL:KitFor(2, 1, 1) == 'Medic', 'crew: the last three, the leader leads the others')
check(tank.seats[0] and tank.seats[1] and tank.seats[2], 'three in the tank')
check(kits[4] == 'Crewman' and kits[5] == 'Crewman' and kits[1] == 'Rifleman' and kits[2] == 'Rifleman')
check(driving ~= nil and driving.near == 110 and driving.x == 900 and drives == 1, 'drives to a stand-off')
check(SL.m_Squads['1:1'].Cmd[1].Target.x == 900 and SL.m_Squads['1:1'].Cmd[2].Kind ~= 'enter' and SL.m_Squads['1:1'].Cmd[5].Kind == 'enter', 'the others on foot, with their leader')
-- in position; stays there
tank.transform.trans = V(800, 0, 0)
fire('FunBots:CommandStatus', driving.id, 'done', '100 m from the point')
run(20)
check(logs('stands 100 m from the objective') == 1 and drives == 1 and #exits == 0)
-- a gunner with a target: it stays. Nobody to fire at for 75 s: closer; not when the road ends there
for _ = 1, 100 do fire('FunBots:BotState', { { p = 6, s = 99 } }); run(1) end
check(drives == 1, 'fights: stays in position')
run(80)
check(drives == 2 and driving.near == 70 and driving.x == 900, 'nobody to fire at: closer, ' .. tostring(driving.near))
fire('FunBots:CommandStatus', driving.id, 'done', '70 m from the point')
tank.transform.trans = V(830, 0, 0)
run(80)
check(drives == 3 and driving.near == 50, 'and closer')
for _ = 1, 3 do fire('FunBots:CommandStatus', driving.id, 'failed', 'only 2 m closer than here'); run(11) end
local s_Drives = drives
run(200)
check(drives == s_Drives and #exits == 0, 'as near as it gets: stays')
tank.transform.trans = V(800, 0, 0)
drives = 1
-- the next flag: on from there
SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 7, armour = 'T90' })
run(2)
check(drives == 2 and driving.x == 1500, 'drives on')
-- gets stuck far away: tries again, then the crew gets out and walks, the tank is left alone
for i = 1, 3 do
	fire('FunBots:CommandStatus', driving.id, 'failed', 'stuck at')
	run(11)
end
check(drives == 4 and logs('gets no nearer than 700 m') == 1, 'three tries: ' .. drives)
run(3)
check(#exits == 3 and exits[3] == driving.targetId and released == 1, 'everybody out, the driver last, key back')
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(800 + i, 0, 5) end
run(200)
check(tank.seats[0] == nil and claims == 2, 'not that one again for a while')
-- another tank; then orders without armour
local second = vehicle(8, 804, 3, 'T90')
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(800 + i, 0, 5) end
run(60)
check(second.seats[0] ~= nil and claims == 3, 'a new one')
exits = {}
SL:SetObjective(1, 1, { kind = 'defend', x = 1500, y = 0, z = 0, ref = 'B', orderId = 8 })
run(5)
check(#exits == 3 and released == 2 and SL:KitFor(1, 1, 1) == 'SquadLeader', 'infantry again')
-- destroyed: the squad goes on on foot
SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 9, armour = 'T90' })
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(800 + i, 0, 5) end
second.transform.trans = V(804, 0, 3)
run(130)
check(claims == 4 and second.seats[0] ~= nil)
for i = 1, 6 do players[i].controlledControllable = nil end
second.transform, second.seats = nil, {}
reset()
run(3)
check(logs('the T90 is gone') == 1 and released == 3)
-- the third man: waited for while he is near, not when he is far away
for l_Round, l_Case in ipairs({ { X = 840, Waits = true }, { X = 1000, Waits = false } }) do
	SL:SetObjective(1, 1, { kind = 'defend', x = 1500, y = 0, z = 0, ref = 'B', orderId = 10 + l_Round })
	run(200)
	local s_Tank = vehicle(20 + l_Round, 804, 3, 'T90')
	for i = 1, 6 do players[i].soldier.worldTransform.trans = V(800 + i, 0, 5) end
	late = 6
	for i = 1, 3 do players[i].soldier.worldTransform.trans = V(1300, 0, 5) end
	players[6].soldier.worldTransform.trans = V(l_Case.X, 0, 5)
	SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 20 + l_Round, armour = 'T90' })
	logged = {}
	for _ = 1, 40 do if s_Tank.seats[0] ~= nil and s_Tank.seats[1] ~= nil then break end run(1) end
	check(s_Tank.seats[1] ~= nil, 'two aboard')
	run(40)
	check(logs('rolls with a crew of 2') == (l_Case.Waits and 0 or 1), 'after 40 s, the third man at ' .. l_Case.X)
	late = nil
	players[6].soldier.worldTransform.trans = V(803, 0, 5)
	run(10)
	check(logs('rolls with a crew of 3') == (l_Case.Waits and 1 or 0), 'the third man is in')
	for i = 1, 6 do players[i].controlledControllable = nil end
	s_Tank.transform, s_Tank.seats = nil, {}
	run(3)
end
-- alone in it: the others are dead. He waits for them, and gets out when nobody comes
for l_Round, l_Back in ipairs({ true, false }) do
	SL:SetObjective(1, 1, { kind = 'defend', x = 1500, y = 0, z = 0, ref = 'B', orderId = 30 + l_Round })
	run(200)
	local s_Tank = vehicle(40 + l_Round, 804, 3, 'T90')
	for i = 1, 6 do players[i].soldier.worldTransform.trans = V(800 + i, 0, 5) end
	SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 40 + l_Round, armour = 'T90' })
	logged, exits, full = {}, {}, 1
	local s_Soldiers = {}
	for _ = 1, 40 do
		if s_Tank.seats[0] ~= nil then break end
		run(1)
	end
	local s_Driver = s_Tank.seats[0]
	check(s_Driver ~= nil, 'a driver')
	for i = 1, 6 do
		if players[i] ~= s_Driver and players[i].id ~= s_Driver then
			players[i].controlledControllable = nil
			for l_Seat, l_Who in pairs(s_Tank.seats) do if l_Who == players[i] or l_Who == players[i].id then s_Tank.seats[l_Seat] = nil end end
			s_Soldiers[i], players[i].soldier = players[i].soldier, nil
		end
	end
	full = 4
	run(120)
	check(logs('rolls with a crew') == 0, 'not alone')
	if l_Back then
		for i, l_Soldier in pairs(s_Soldiers) do players[i].soldier = l_Soldier end
		run(40)
		check(logs('rolls with a crew of 3') == 1, 'they came back')
	else
		run(90)
		check(logs('nobody came to man the T90') == 1 and logs('rolls with a crew') == 0, 'nobody came')
		for i, l_Soldier in pairs(s_Soldiers) do players[i].soldier = l_Soldier end
	end
	for i = 1, 6 do players[i].controlledControllable = nil end
	s_Tank.transform, s_Tank.seats = nil, {}
	run(3)
end
-- alone in it, the rest of the squad far off: he drives to them, and his crew gets in there
SL:SetObjective(1, 1, { kind = 'defend', x = 1500, y = 0, z = 0, ref = 'B', orderId = 50 })
run(200)
local s_Bus = vehicle(50, 804, 3, 'T90')
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(i >= 5 and 800 + i or 1300, 0, 5) end
SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 51, armour = 'T90' })
logged, full = {}, 1
for _ = 1, 40 do if s_Bus.seats[0] == nil then run(1) end end
check(s_Bus.seats[0] ~= nil and logs('2 of the squad to crew') == 1, 'a driver')
local s_Other = s_Bus.seats[0].id == 5 and players[6] or players[5]
s_Other.controlledControllable = nil
s_Other.soldier.worldTransform.trans = V(1300, 0, 5) -- died, came back at the rally point
full, driving = 4, nil
local s_Busy = SL.m_Squads['1:1'].Armour.Crew[s_Other.id]
SL.m_Squads['1:1'].Armour.Crew[s_Other.id] = nil
check(s_Busy, 'was in the crew')
run(60)
check(driving ~= nil and driving.x == 1300 and driving.near == 30 and logs('it goes to the squad') == 1, 'drives to them')
s_Bus.transform.trans = V(1303, 0, 3)
fire('FunBots:CommandStatus', driving.id, 'done', '30 m from the point')
run(20)
check(s_Bus.seats[1] ~= nil and s_Bus.seats[2] ~= nil and logs('rolls with a crew of 3') == 1 and driving.x == 1500, 'crew aboard')
for i = 1, 6 do players[i].controlledControllable = nil end
s_Bus.transform, s_Bus.seats = nil, {}
run(3)

-- the start of a round, the tank is not there yet: three stay at the base for it, the leader goes on with the others.
-- Later in the round nobody waits, and nobody walks back 400 m
fire('Level:Destroy')
for _, v in ipairs(entities) do v.transform = nil end
entities = {}
fire('RMCommander:RMState', { kits = kits, bases = { { team = 1.0, x = 1100, y = 0, z = 0 }, { team = 2.0, x = 5000, y = 0, z = 0 } } })
for i = 1, 6 do kits[i] = 'Rifleman'; players[i].soldier.worldTransform.trans = V(1100 + i, 0, 5) end
reset()
logged = {}
SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 60, armour = 'T90' })
run(60)
check(logs('3 of the squad stay at the base for the T90') == 1 and kits[4] == 'Crewman' and kits[1] == 'Rifleman', 'waits, dressed')
check(SL.m_Squads['1:1'].Cmd[1].Target.x == 1500 and SL.m_Squads['1:1'].Cmd[5].Kind == 'hold', 'the others are on their way')
players[1].soldier.worldTransform.trans = V(1498, 0, 0)
players[2].soldier.worldTransform.trans = V(1498, 0, 0)
players[3].soldier.worldTransform.trans = V(1498, 0, 0)
run(60)
check(SL.m_Squads['1:1'].Phase == 'engage', 'and take the flag without them')
local s_New = vehicle(60, 1103, 3, 'T90')
run(20)
check(logs('the T90 is there') == 1 and logs('rolls with a crew of 3') == 1 and SL.m_Squads['1:1'].Phase == 'engage', 'the crew starts')
for i = 1, 6 do players[i].controlledControllable = nil end
s_New.transform, s_New.seats = nil, {}
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(1100 + i, 0, 5) end
run(200)
check(SL.m_Squads['1:1'].Armour == nil, 'lost: nobody waits for the next one')
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(1500, 0, 5) end
vehicle(61, 1103, 3, 'T90')
run(60)
check(SL.m_Squads['1:1'].Armour == nil, 'nobody walks back for it')
players[5].soldier.worldTransform.trans, players[6].soldier.worldTransform.trans = V(1104, 0, 0), V(1105, 0, 0)
run(30)
check(entities[#entities].seats[1] ~= nil, 'two came back at the base: they take it')
for _, v in ipairs(entities) do v.transform, v.seats = nil, {} end
for i = 1, 6 do players[i].controlledControllable = nil end
run(3)
-- no road to the flag: the commander hears it once, with the first answer; at the end of a road 170 m off after a while
local function noRoad()
	local s_N = 0
	for _, e in ipairs(sent) do if e.name == 'RMCommander:SquadReport' and e.args[3] == 'no-road' then s_N = s_N + 1 end end
	return s_N
end
SL:SetObjective(1, 1, { kind = 'defend', x = 1500, y = 0, z = 0, ref = 'B', orderId = 40 })
run(200)
local third = vehicle(30, 804, 3, 'T90')
for i = 1, 6 do players[i].soldier.worldTransform.trans = V(800 + i, 0, 5) end
SL:SetObjective(1, 1, { kind = 'attack', x = 1500, y = 0, z = 0, ref = 'B', orderId = 41, armour = 'T90' })
run(20)
fire('FunBots:CommandStatus', driving.id, 'executing', '136 m of driving ends 473 m from the objective')
reset()
run(5)
check(noRoad() == 1, 'the first answer: no road, ' .. noRoad())
SL:SetObjective(1, 1, { kind = 'attack', x = 1000, y = 0, z = 0, ref = 'C', orderId = 42, armour = 'T90' })
run(2)
fire('FunBots:CommandStatus', driving.id, 'executing', '30 m of driving ends 165 m from the objective')
reset()
run(2)
check(noRoad() == 0, '165 m: it can fire from there')
third.transform.trans = V(830, 0, 3)
fire('FunBots:CommandStatus', driving.id, 'done', '170 m from the point')
run(80)
for _ = 1, 3 do fire('FunBots:CommandStatus', driving.id, 'failed', 'no useful reachable vehicle route'); run(11) end
check(noRoad() == 0, 'just tried to get closer')
run(80)
check(noRoad() == 1, 'nobody to fire at and no way closer: ' .. noRoad())

-- the commander then sends armour to its other flag, and on foot when there is none
local s_Flags = { { id = 1, name = 'A', owner = 1, x = 0, y = 0, z = 0, next = { 2 }, active1 = false, active2 = true },
	{ id = 2, name = 'B', owner = 0, x = 900, y = 0, z = 0, next = { 3 }, active1 = true, active2 = true },
	{ id = 3, name = 'C', owner = 2, x = 2000, y = 0, z = 0, next = {}, active1 = false, active2 = false } }
for l_Squad = 2, 5 do player(100 + l_Squad, 1, l_Squad, 0, 0, true, true) end
commander.m_State = { round = { state = 'InGame' }, flags = s_Flags, bases = {}, keys = { { team = 1, name = 'T90', squad = 0, icon = 14 } } }
commander.m_NoRoad = {}
local function mounted(now)
	commander.m_Plan = {}
	commander:_PlanTeam(1, now)
	for l_Key, l_Plan in pairs(commander.m_Plan) do if l_Plan.armour ~= nil then return l_Plan.ref, l_Key end end
end
local s_Ref, s_Key = mounted(0)
check(s_Ref == 'B', 'armour attacks')
commander:OnSquadReport(1.0, tonumber(s_Key:match(':(%d+)')) + 0.0, 'no-road', '', 0, 0, 0)
check(mounted(1) == 'A', 'no road there: it defends the other flag')
commander.m_NoRoad['1:A'] = 500
check(mounted(1) == nil, 'no road anywhere: infantry')
check(mounted(100000) == 'B', 'forgotten after a while')
for _, l in ipairs(logged) do check(not l:find('ERROR', 1, true), l) end
print = quiet
print('PASS: key plan, crew waits at the base, pickup, claim, Crewman kit, crew of three, stand-off, next flag, stuck = out and on foot, infantry again, destroyed')
