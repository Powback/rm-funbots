-- Deterministic test for SquadAI/ContactDrill through the loaded SquadLeaderAI, against a fake engine: roles, bounds,
-- flank, assault, covering fire, fall back, and the two limits that ended deadlocks (50 s, 70 m from the objective).
--   tools/lua54 tools/test-squad-drill.lua   (vu-devenv: ./dev lua run tools/test-squad-drill.lua)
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
EntityManager = { GetIterator = function() return { Next = function() end } end }
MathUtils = { GetRandomInt = function() return 1 end }
local logged = {}
print = function(p_Line) logged[#logged + 1] = p_Line end

local function check(cond, what) if not cond then error('FAIL: ' .. what, 2) end end
local function at(p, x, z) p.soldier.worldTransform.trans = V(x, 0, z or 0) end
-- what each bot shoots at and how suppressed it is, as fun-bots publishes it every second
local shoots, sup = {}, {}
local function tick(seconds)
	for i = 1, math.floor(seconds / 0.1 + 0.5) do
		if i % 10 == 1 then
			local rows = {}
			for _, p in ipairs(players) do rows[#rows + 1] = { p = p.id, st = 'Moving', mv = 'command', s = shoots[p.id] or 0, sup = sup[p.id] or 0, n = 0, v = 0 } end
			fire('FunBots:BotState', rows)
		end
		fire('UpdateManager:Update', 0.1, 1)
	end
end
local function last(id, kind)
	for i = #sent, 1, -1 do
		local c = sent[i].args[1]
		if sent[i].name == 'FunBots:Command' and c.targetId == id and (kind == nil and c.kind ~= 'fire' or c.kind == kind) then return c end
	end
end
local function status(id, s) fire('FunBots:CommandStatus', last(id).id, s, '') end
local function report()
	for i = #logged, 1, -1 do if logged[i]:find('CONTACT REPORT', 1, true) then return logged[i] end end
end
local function squadReport(kind)
	local n = 0
	for _, e in ipairs(sent) do if e.name == 'RMCommander:SquadReport' and e.args[3] == kind then n = n + 1 end end
	return n
end

-- leader 1, medic 2, automatic rifleman 3, rifleman 4 in contact; rifleman 5 just respawned 200 m back; the enemy 80 m ahead
player(1, 1, 1, 0, 0, true, true); player(2, 1, 1, 2, 0, true); player(3, 1, 1, 3, 0, true); player(4, 1, 1, 4, 0, true)
player(5, 1, 1, -200, 0, true)
local s_Enemy = player(99, 2, 0, 80, 0, true)
fire('RMCommander:RMState', { round = {}, flags = {}, bases = {}, kits = { [1] = 'SquadLeader', [2] = 'Medic', [3] = 'AutomaticRifleman', [4] = 'Rifleman', [5] = 'Rifleman' } })
SL:SetObjective(1, 1, { kind = 'attack', x = 400, y = 0, z = 0, ref = 'B', orderId = 7 })
shoots[1] = 99
tick(1.5)
check(squadReport('contact') == 1, 'a shooting member starts one contact')
check(last(1).kind == 'hold', 'the leader shoots unsuppressed: it fights from where it stands')
local c = last(3)
check(c.kind == 'move' and c.cover.x == 80 and c.pinned and c.manoeuvre, 'the automatic rifleman without a target goes to cover facing the enemy')
c = last(3, 'fire')
check(c and c.at == 99 and c.seconds == 5, 'and puts covering fire on the enemy')
c = last(2)
check(c.kind == 'move' and math.abs(c.x - 24) < 0.01 and c.cover.x == 80 and c.manoeuvre, 'the lead bounds 22 m nearer, to cover')
check(last(4).kind == 'follow' and last(4).leader == 2, 'the pair stays together')
check(last(5).kind == 'move' and last(5).x == 0 and last(5).cover == nil, 'a member 200 m back goes to the leader, no role')
sup[1] = 0.6
tick(1)
check(last(1).kind == 'move' and last(1).cover ~= nil, 'suppressed: to cover after all')
status(1, 'done')
-- bound reached: the next one; in range: the flank, 18 m beside the enemy; no way there: the other side
at(players[2], 24); status(2, 'done'); tick(1)
check(math.abs(last(2).x - 46) < 0.01 and last(2).cover ~= nil, 'the next bound')
at(players[2], 46); status(2, 'done'); tick(1)
check(last(2).x == 80 and last(2).z == 18 and last(2).cover == nil, 'in range: the flank point')
status(2, 'failed'); tick(1)
check(last(2).z == -18, 'no way there: the other side')
at(players[2], 80, -15); tick(1)
check(last(2).x == 80 and last(2).z == 0, 'at the flank: assault')
at(players[2], 80, -5); tick(0.5)
check(last(1).x == 80, 'taken: the base of fire moves up')
tick(1)
check(report() and report():find('outcome taken', 1, true) and report():find('members 5 -> 5', 1, true) and report():find('bounds 2', 1, true), tostring(report()))
check(squadReport('clear') == 1, 'reported clear')
-- the cooldown: still shooting, no new contact for 40 s
sent = {}
tick(35)
check(squadReport('contact') == 0, 'cooldown')

-- a stand-off ends after 50 s; covering fire at a hidden enemy does not keep it alive (that ends 12 s after the last sight)
for i = 1, 5 do at(players[i], i) end
sup, shoots = {}, { [1] = 99 }
s_Enemy.soldier.worldTransform.trans = V(80, 0, 0)
tick(10)
check(squadReport('contact') == 1, 'the next contact')
for _ = 1, 40 do status(2, 'executing'); tick(1) end
check(squadReport('clear') == 0, 'still on')
tick(8)
check(squadReport('clear') == 1 and report():find('outcome timeout', 1, true) ~= nil, 'ends after 50 s: ' .. report())
sent, shoots = {}, { [1] = 99 }
tick(41)
check(squadReport('contact') == 1, 'a third contact')
shoots = {}
tick(2)
shoots = { [1] = 99 } -- fun-bots shows the burst the squad asked for
tick(3)
shoots = {}
tick(10)
check(squadReport('clear') == 1 and report():find('outcome over', 1, true) ~= nil, 'over 12 s after the last sighting: ' .. report())

-- three of five lost against two: everyone left goes back 30 m, the contact ends there
player(98, 2, 0, 82, 0, true)
sent, shoots = {}, { [1] = 99, [2] = 98 }
tick(41)
check(squadReport('contact') == 1, 'a fourth contact')
for i = 3, 5 do players[i].soldier.isAlive = false end
at(players[1], 0); at(players[2], 1)
tick(1)
check(squadReport('fallback') == 1 and last(1).x < -25 and last(2).cover ~= nil and last(2).pinned, 'fall back to cover')
status(1, 'done'); status(2, 'done')
tick(1)
check(report():find('outcome fellback', 1, true) ~= nil, 'over once everyone is there: ' .. report())
for i = 3, 5 do players[i].soldier.isAlive = true end

-- within 70 m of the objective there is no drill
tick(41)
for i = 1, 5 do at(players[i], 335 + i) end
s_Enemy.soldier.worldTransform.trans = V(390, 0, 0)
sent, shoots = {}, { [1] = 99 }
tick(100)
check(squadReport('contact') == 0, 'no drill next to the objective')

-- a mate is down: the medic goes right up to it, on through a firefight, and revives it within RealityMod's reach
shoots, sent = {}, {}
local s_Down = players[4]
s_Down.corpse = { isManDown = true, isDead = false, worldTransform = { trans = V(355, 0, 0) } }
s_Down.soldier = nil
tick(6)
c = last(2)
check(c.kind == 'move' and c.x == 355 and c.near == 1.5 and c.manoeuvre and c.pinned, 'the medic walks to the downed mate')
local function revives()
	local n = 0
	for _, e in ipairs(sent) do if e.name == 'RMCommander:Revive' and e.args[1] == 2 and e.args[2] == 4 then n = n + 1 end end
	return n
end
check(revives() == 0, 'not from afar')
at(players[2], 351.5); tick(1)
check(revives() >= 1, 'revives from 3.5 m')

-- the downed mate leaves the server (a bot makes room for a player who joins): his object is gone, the squad goes on
table.remove(players, 4)
for l_Key in pairs(s_Down) do s_Down[l_Key] = nil end
setmetatable(s_Down, { __index = function() error('Attempted to access a destroyed player object.') end })
sent = {}
tick(70)
for _, l_Line in ipairs(logged) do check(not l_Line:find('destroyed', 1, true), 'the squad goes on without him: ' .. l_Line) end
check(revives() == 0 and #sent > 0, 'nobody is sent to him any more, the others still get their orders')
for _, l_Line in ipairs(logged) do check(not l_Line:find('ERROR', 1, true), l_Line) end
print = quiet
print('PASS: base of fire (from position, cover, covering fire), bounds, flank on either side, assault, stragglers without a role, 50 s limit, 40 s cooldown, covering fire is no sighting, fall back, no drill within 70 m of the objective; the medic gets to a downed mate, and the squad goes on when that mate leaves')
