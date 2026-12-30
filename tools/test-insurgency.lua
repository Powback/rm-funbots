-- Insurgency and Skirmish rounds for the squad AI, against a fake engine and a fake RealityMod.
--   lua tools/test-insurgency.lua
local HERE = arg and arg[0] and arg[0]:match('^(.*)/tools/[^/]+$') or '.'
function class()
	local c = {}
	c.__index = c
	return setmetatable(c, { __call = function(cls, ...) local o = setmetatable({}, cls); if o.__init then o:__init(...) end; return o end })
end
local subs, sent, players, logged = {}, {}, {}, {}
Events = {
	Subscribe = function(_, name, obj, fn) subs[name] = subs[name] or {}; table.insert(subs[name], function(...) return fn(obj, ...) end) end,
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
EntityManager = { GetIterator = function() return { Next = function() end } end }
SharedUtils = { GetLevelName = function() return 'Levels/XP3_Desert/XP3_Desert' end }
local function pick(pred) local o = {} for _, p in ipairs(players) do if pred(p) then o[#o + 1] = p end end return o end
PlayerManager = {
	GetPlayers = function() return players end,
	GetPlayerById = function(_, id) return pick(function(p) return p.id == id end)[1] end,
	GetPlayersBySquad = function(_, t, s) return pick(function(p) return p.teamId == t and p.squadId == s end) end,
	GetPlayersByTeam = function(_, t) return pick(function(p) return p.teamId == t end) end,
}
local loaded = {}
function require(name)
	if loaded[name] == nil then loaded[name] = dofile(HERE .. '/ext/Server/' .. name .. '.lua') end
	return loaded[name]
end
local out = print
print = function(t) logged[#logged + 1] = tostring(t) end
local Bots, SL = require('SquadAI/Bots'), require('SquadAI/SquadLeaderAI')
require('SquadAI/CommanderAI')
require('Executor/CommanderExecutor')
local function check(cond, what) if not cond then error('FAIL: ' .. what, 2) end end
local state, kits = nil, {}
local function run(seconds)
	for _ = 1, seconds do
		if state ~= nil then state.kits = kits; fire('RMCommander:RMState', state) end
		for _ = 1, 10 do fire('UpdateManager:Update', 0.1, 1) end
	end
end
-- squads of four, 1000 m from everything
local function squad(team, id, x, z)
	for i = 1, 4 do
		local s_Id = team * 1000 + id * 10 + i
		players[#players + 1] = { id = s_Id, name = 'P' .. s_Id, teamId = team, squadId = id, onlineId = 0, isSquadLeader = i == 1,
			SetSquadLeader = function(self, on) self.isSquadLeader = on end,
			soldier = { isAlive = true, health = 100, worldTransform = { trans = V(x + i, 0, z), forward = V(1, 0, 0) } } }
	end
end
local function put(team, id, x, z)
	for i, p in ipairs(PlayerManager:GetPlayersBySquad(team, id)) do p.soldier.worldTransform.trans = V(x + i * 0.5, 0, z) end
end
local function where(team, id) return SL:GetObjective(team, id) end
local function count(name, pred)
	local n = 0
	for _, e in ipairs(sent) do if e.name == name and (pred == nil or pred(e.args)) then n = n + 1 end end
	return n
end

for i = 1, 3 do squad(1, i, 0, i * 20); squad(2, i, 1000, i * 20) end
local SITES = { { x = 200, y = 0, z = 0 }, { x = 400, y = 0, z = 300 }, { x = 600, y = 0, z = 0 }, { x = 800, y = 0, z = -300 }, { x = 640, y = 0, z = 60 } }
local function round(name, caches)
	return { round = { state = name }, flags = {}, caches = caches, cacheSites = SITES, fobs = {},
		bases = { { team = 1, name = 'US Main', x = 0, y = 0, z = 0 }, { team = 2, name = 'INS Main', x = 1000, y = 0, z = 0 } } }
end

-- before the round: hold, and one bot of every attacking squad asks for the kit with the C4
state = round('PreGame', {})
run(9)
check(where(1, 1).kind == 'hold' and where(2, 1).kind == 'hold', 'everybody holds before the round')
local function kitsOf(team)
	local s_Kits = {}
	for _, p in ipairs(PlayerManager:GetPlayersBySquad(team, 1)) do s_Kits[#s_Kits + 1] = SL:KitFor(p.id, team, 1) end
	return table.concat(s_Kits, ' ')
end
check(kitsOf(1) == 'SquadLeader Medic CombatEngineer AutomaticRifleman', 'attackers: an engineer in the squad: ' .. kitsOf(1))
check(kitsOf(2) == 'SquadLeader Medic AutomaticRifleman LightAntiTank', 'defenders: no engineer: ' .. kitsOf(2))
kits = { [1013] = 'CombatEngineer', [1023] = 'CombatEngineer' }

-- the cache is unknown to the attackers: every squad searches another place, nobody goes by where it really is
state = round('InGame', { { id = 1, x = 600, y = 0, z = 0, visible = false } })
run(10)
local s_Seen = {}
for i = 1, 3 do
	local o = where(1, i)
	check(o.kind == 'attack' and tostring(o.ref):find('^search ') and o.cache == nil, 'attackers search: ' .. tostring(o.ref))
	check(not s_Seen[o.ref], 'each squad another place')
	s_Seen[o.ref] = true
end
check(where(1, 1).x == 200, 'the nearest place first')
-- the defenders know it: most guard it, the rest on the way from the attackers' base
check(where(2, 1).kind == 'defend' and where(2, 1).x == 600 and where(2, 2).x == 600, 'defenders guard the cache')
check(where(2, 3).kind == 'defend' and math.abs(where(2, 3).x - 540) < 0.01, 'one squad 60 m in front of it')
check(where(2, 1).threat.x == 0, 'they face the attackers\' base')

-- nothing at the first place: on to another one; an objective stays the same while a squad is on its way
local s_Second = where(1, 2).ref
put(1, 1, 200, 0); run(10)
check(where(1, 1).ref ~= 'search 1' and where(1, 2).ref == s_Second, 'searched: the next place, the others go on')

-- RealityMod's marker (72 m off): only the places around it
state.caches[1].visible, state.caches[1].markerX, state.caches[1].markerZ = true, 660, 40
run(10)
for i = 1, 3 do check(where(1, i).x == 600 or where(1, i).x == 640, 'marked: the places around the marker, not ' .. where(1, i).x) end

-- a cache in the wrong place of the message: ignored, not walked to
state.caches[2] = { id = 2, x = 0 / 0, y = 0, z = 0 }
run(2)
state.caches[2] = nil

-- squad 3 (no engineer) sees it: the squads with C4 go first
sent = {}
put(1, 3, 612, 0); run(9)
check(where(1, 1).cache == 1 and where(1, 1).x == 600 and where(1, 2).cache == 1, 'found: the squads with C4 assault it')
check(where(1, 3).cache == nil and math.abs(where(1, 3).x - 540) < 0.01, 'the third behind them, on the way from their base')

-- the engineer walks up to it, asks RealityMod, and once it says yes he does not ask again
put(1, 1, 580, 0); sent = {}; run(3)
check(count('FunBots:Command', function(a) return a[1].targetId == 1013 and a[1].kind == 'move' and a[1].x == 600 and a[1].near == 1.5 end) == 1, 'the engineer walks to the cache')
check(count('RMCommander:PlantC4') == 0, 'not from 20 m')
PlayerManager:GetPlayerById(1013).soldier.worldTransform.trans = V(601, 0, 0)
sent = {}; run(12)
check(count('RMCommander:PlantC4', function(a) return a[1] == 1013 and a[2] == 1 end) >= 2, 'plants, again when nobody answers')
fire('RMCommander:LogisticsResult', 1013.0, 'c4', true, 'planted')
sent = {}; run(12)
check(count('RMCommander:PlantC4') == 0, 'planted: waits')

-- the engineer dies: his place is free, nothing breaks
local s_Dead = PlayerManager:GetPlayerById(1013)
local s_Soldier = s_Dead.soldier
s_Dead.soldier = nil
run(3)
s_Dead.soldier = s_Soldier

-- destroyed, the next cache is unknown again. The place of the first is not searched any more, the others are
state = round('InGame', { { id = 2, x = 200, y = 0, z = 0, visible = false } })
for i = 1, 3 do put(1, i, 0, i * 20) end
run(10)
for i = 1, 3 do check(where(1, i).cache == nil and tostring(where(1, i).ref):find('^search ') and where(1, i).x ~= 600, 'the next cache: search again') end
check(where(1, 1).x == 200 or where(1, 2).x == 200 or where(1, 3).x == 200, 'also where they looked before')
check(where(2, 1).x == 200, 'the defenders guard the next one')
-- a place nobody reaches is given up after some minutes
local s_Before = where(1, 1).ref
run(430)
check(where(1, 1).ref ~= s_Before, 'gives up a place it can\'t reach')

-- no real position: no command, the bot keeps the one it has
local s_State = { Team = 1, Squad = 1, Cmd = {} }
sent = {}
check(Bots:Walk(s_State, players[1], V(0 / 0, 0, 0)) == nil and Bots:Walk(s_State, players[1], V(1, 0, math.huge)) == nil, 'NaN and infinity')
check(Bots:Walk(s_State, players[1], V(1, 0, 1), { cover = { x = 0 / 0, y = 0, z = 0 } }) == nil and #sent == 0, 'no NaN as the enemy\'s position')
check(Bots:Walk(s_State, players[1], V(1, 0, 1)) ~= nil and #sent == 1, 'a real one goes out')

-- Skirmish: flags in a lane. Two each at first, then team 1 owns all but the last
local function skirmish(owners)
	local s_Round = round('InGame', nil)
	s_Round.cacheSites = nil
	for i, l_Owner in ipairs(owners) do
		s_Round.flags[i] = { id = i, name = 'F' .. i, owner = l_Owner, x = i * 200, y = 0, z = 0, next = { owners[i + 1] and i + 1 },
			active1 = l_Owner ~= 1 and (i == 1 or owners[i - 1] == 1), active2 = l_Owner ~= 2 and (i == #owners or owners[i + 1] == 2) }
	end
	return s_Round
end
state = skirmish({ 1, 1, 2, 2 }); run(10)
check(where(1, 1).kind == 'attack' and where(1, 1).ref == 'F3' and where(1, 3).ref == 'F2', 'skirmish: team 1 attacks F3, holds F2')
check(where(2, 1).kind == 'attack' and where(2, 1).ref == 'F2' and where(2, 3).ref == 'F3', 'skirmish: team 2 attacks F2, holds F3')
check(kitsOf(1) == 'SquadLeader Medic AutomaticRifleman LightAntiTank', 'skirmish: the normal kits')
state = skirmish({ 1 }); run(10)
check(where(1, 1).kind == 'defend' and where(1, 1).ref == 'F1' and where(2, 1).kind == 'attack', 'skirmish: one flag')

for _, l_Line in ipairs(logged) do check(not l_Line:find('ERROR', 1, true), l_Line) end
out('PASS insurgency: kits, search, marker, found, C4, next cache, guards, no NaN; skirmish lane')
