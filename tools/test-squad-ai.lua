-- Deterministic test for the loaded SquadAI (SquadAI/Bots, SquadLeaderAI, CommanderAI) and the executor's hand-off,
-- against a fake engine: every move goes out as a FunBots:Command, nothing reads fun-bots' internals.
--   gather -> near members follow the leader, far ones are routed to where the squad meets (a leader spawned 200 m
--   from its squad goes to the squad); move -> the leader routed to the objective, members on its trail, the leader
--   paces the squad by the median member distance (halts, walks on when they closed in or stopped closing in);
--   engage -> posts around the objective, 'done' reported on the order; kits by squad role; an automatic order from
--   the database goes to the squad leader AI, a human order takes the squad away; a squad command tagged sq<order>
--   reports the bot as working on that order; CommanderAI plans attack + defend from RealityMod's state.
--   tools/lua54 tools/test-squad-ai.lua   (vu-devenv: ./dev lua run tools/test-squad-ai.lua)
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
EntityManager = { GetIterator = function() return { Next = function() end } end }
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
local CAI = require('SquadAI/CommanderAI')
local Exec = require('Executor/CommanderExecutor')

local function tick(seconds)
	for _ = 1, math.floor(seconds / 0.1 + 0.5) do fire('UpdateManager:Update', 0.1, 1) end
end
local function commands(pred)
	local o = {}
	for _, e in ipairs(sent) do
		if e.name == 'FunBots:Command' and (pred == nil or pred(e.args[1])) then o[#o + 1] = e.args[1] end
	end
	return o
end
local function check(cond, what) if not cond then error('FAIL: ' .. what, 2) end end

-- a bot squad: leader 1 at the origin, member 2 close, member 3 40 m away
local p1 = player(1, 1, 1, 0, 0, true, true)
local p2 = player(2, 1, 1, 3, 3, true)
local p3 = player(3, 1, 1, 40, 0, true)
SL:SetObjective(1, 1, { kind = 'attack', x = 200, y = 0, z = 0, ref = 'B', orderId = 7 })
tick(1)
local follows = commands(function(c) return c.kind == 'follow' end)
check(#follows == 1 and follows[1].leader == 1 and follows[1].targetId == 2 and follows[1].targetKind == 'unit', 'gather: a near member follows the leader')
local gatherRoute = commands(function(c) return c.kind == 'move' and c.targetId == 3 end)
check(#gatherRoute == 1 and gatherRoute[1].x == 3 and gatherRoute[1].z == 3, 'gather: a member 40 m away is routed to where the squad meets')
check(#commands(function(c) return c.kind == 'hold' and c.targetId == 1 end) == 1, 'gather: the leader (where the squad is) holds')
check(follows[1].id:match('^sq7%.') ~= nil and follows[1].quiet, 'commands carry the order id and are quiet')
tick(1)
check(#commands(function(c) return c.kind == 'follow' end) == 1, 'follow is sent once')

-- the far member arrived: it follows too, the squad is together and moves out
p3.soldier.worldTransform.trans = V(5, 0, -4)
sent = {}
tick(3)
check(#commands(function(c) return c.kind == 'follow' and c.targetId == 3 end) == 1, 'gather: an arrived member follows the leader')
local leaderMove = commands(function(c) return c.kind == 'move' and c.targetId == 1 end)
check(#leaderMove == 1 and leaderMove[1].x == 200 and not leaderMove[1].direct, 'move: the leader is routed to the objective')
check(#commands(function(c) return c.targetId ~= 1 and c.kind ~= 'follow' end) == 0 and #commands(function(c) return c.targetId == 2 end) == 0,
	'move: members close by stay on the leader\'s trail (follow sent once)')
local found
for _, e in ipairs(sent) do if e.name == 'RMCommander:OrderStatus' and e.args[1] == 7 and e.args[2] == 'executing' then found = true end end
check(found, 'move: executing reported on the order')
-- the leader's command ends short: a fresh route at once
fire('FunBots:CommandStatus', leaderMove[1].id, 'done', '1/1 arrived, holding')
sent = {}
tick(0.6)
check(#commands(function(c) return c.kind == 'move' and c.targetId == 1 end) == 1, 'move: a finished leader route is renewed')

-- the squad fell behind (median member distance over PACE_HALT): the leader halts, far members are routed to it
p1.soldier.worldTransform.trans = V(80, 0, 0)
sent = {}
tick(1)
check(#commands(function(c) return c.kind == 'hold' and c.targetId == 1 end) == 1, 'move: the leader halts for a squad behind')
local routed = commands(function(c) return c.kind == 'move' and c.targetId ~= 1 end)
check(#routed == 2 and routed[1].x == 80, 'move: members far behind are routed to the leader')
-- they caught up: on the trail again, the leader walks on
p2.soldier.worldTransform.trans = V(75, 0, 3)
p3.soldier.worldTransform.trans = V(72, 0, -3)
sent = {}
tick(1)
check(#commands(function(c) return c.kind == 'follow' end) == 2, 'move: caught-up members follow the trail again')
check(#commands(function(c) return c.kind == 'move' and c.targetId == 1 end) == 1, 'move: the leader walks on after the halt')

-- no halt where a bot of another squad is stuck behind the leader (the end of a gangway)
player(77, 1, 5, 121, 0, true)
p1.soldier.worldTransform.trans = V(120, 0, 0)
fire('FunBots:BotState', { { p = 77, st = 'Moving', mv = 'command', s = 0, n = 5, v = 0, stk = 4.0 } })
sent = {}
tick(2)
check(#commands(function(c) return c.kind == 'hold' and c.targetId == 1 end) == 0, 'pace: does not keep another squad in a passage')
table.remove(players)
p1.soldier.worldTransform.trans = V(80, 0, 0)
tick(12)

-- a squad that stops closing in (stuck, fighting): the leader walks on after PACE_STALL s and does not halt again at once
p1.soldier.worldTransform.trans = V(120, 0, 0)
sent = {}
tick(1)
check(#commands(function(c) return c.kind == 'hold' and c.targetId == 1 end) == 1, 'pace: halts for a squad 45 m behind')
sent = {}
tick(9)
check(#commands(function(c) return c.kind == 'move' and c.targetId == 1 end) == 1, 'pace: walks on when the squad stopped closing in')
sent = {}
tick(3)
check(#commands(function(c) return c.kind == 'hold' and c.targetId == 1 end) == 0, 'pace: no new halt during the cooldown')
p2.soldier.worldTransform.trans = V(117, 0, 3)
p3.soldier.worldTransform.trans = V(114, 0, -3)
tick(1)

-- the squad stands in its leader's way (a corridor one soldier wide): everybody walks on by himself, then follows again
p1.soldier.worldTransform.trans = V(118, 0, 0)
p2.soldier.worldTransform.trans = V(119, 0, 0)
tick(1)
sent = {}
tick(7)
local onward = commands(function(c) return c.kind == 'move' and c.targetId ~= 1 and c.x == 200 end)
check(#onward == 2, 'jam: the members walk to the objective themselves: ' .. #onward)
p1.soldier.worldTransform.trans = V(125, 0, 0)
p2.soldier.worldTransform.trans = V(130, 0, 0)
p3.soldier.worldTransform.trans = V(131, 0, 0)
sent = {}
tick(13)
check(#commands(function(c) return c.kind == 'follow' end) == 2, 'jam: over, on the trail again')

-- at the objective: posts and done
p1.soldier.worldTransform.trans = V(196, 0, 0)
sent = {}
tick(1.5)
local posts = commands(function(c) return c.kind == 'move' and c.targetId ~= 1 and not c.direct end)
check(#posts == 2, 'engage: members routed to posts')
for _, c in ipairs(posts) do check(math.abs(math.sqrt((c.x - 200) ^ 2 + c.z ^ 2) - 9) < 0.01, 'engage: posts on the attack ring') end
found = nil
for _, e in ipairs(sent) do if e.name == 'RMCommander:OrderStatus' and e.args[1] == 7 and e.args[2] == 'done' then found = true end end
check(found, 'engage: done reported on the order')

-- a leader that spawned 200 m from its squad: it goes to the squad, the squad does not wait for it
local q1 = player(31, 2, 4, 200, 0, true, true)
local q2 = player(32, 2, 4, 0, 0, true)
local q3 = player(33, 2, 4, 4, 2, true)
local q4 = player(34, 2, 4, -3, 3, true)
SL:SetObjective(2, 4, { kind = 'attack', x = -300, y = 0, z = 0, ref = 'A', orderId = 21 })
sent = {}
tick(1)
local toSquad = commands(function(c) return c.kind == 'move' and c.targetId == 31 end)
check(#toSquad == 1 and math.abs(toSquad[1].x) <= 5 and math.abs(toSquad[1].z) <= 5, 'gather: a leader far from its squad is routed to it')
check(#commands(function(c) return c.kind == 'hold' and (c.targetId == 32 or c.targetId == 33 or c.targetId == 34) end) == 3, 'gather: the squad holds where it is')
q1.soldier.worldTransform.trans = V(2, 0, 1)
sent = {}
tick(2)
check(#commands(function(c) return c.kind == 'move' and c.targetId == 31 and c.x == -300 end) == 1, 'gather: together, the leader leads to the objective')
for _, q in ipairs({ q1, q2, q3, q4 }) do q.squadId = 0 end

-- stuck members: reported once per spot, never killed; a follower is routed to its leader first
local f1 = player(41, 1, 5, 500, 0, true, true)
local f2 = player(42, 1, 5, 503, 0, true) -- follows, then its leader walks off without it
local f3 = player(43, 1, 5, 504, 0, true) -- the same, but in a firefight
SL:SetObjective(1, 5, { kind = 'attack', x = 900, y = 0, z = 0, ref = 'F', orderId = 31 })
tick(3) -- together, moving out
f1.soldier.worldTransform.trans = V(520, 0, 0)
local function frozen(name)
	local s_N, s_Text = 0, nil
	for _, e in ipairs(sent) do
		if e.name == 'RMCommander:SquadReport' and e.args[3] == 'frozen' and e.args[4]:find(name .. ' frozen', 1, true) then s_N, s_Text = s_N + 1, e.args[4] end
	end
	return s_N, s_Text
end
sent = {}
for _ = 1, 40 do
	fire('FunBots:BotState', { { p = 41, st = 'Moving', mv = 'command', s = 0, n = 5, v = 0 },
		{ p = 42, st = 'Moving', mv = 'follow', f = 41, s = 0, n = 3, v = 3 }, { p = 43, st = 'Attacking', mv = 'follow', f = 41, s = 9, n = 3, v = 0 } })
	tick(4)
end
check(#commands(function(c) return c.kind == 'move' and c.targetId == 42 and c.x == 520 end) >= 1, 'frozen: a follower that stands is routed to its leader')
local s_Count, s_Text = frozen('P42')
check(s_Count == 1 and s_Text:find('(503,0,0)', 1, true) ~= nil, 'frozen: still standing there, reported once: ' .. s_Count)
check(frozen('P41') == 1, 'frozen: the leader with a route it does not walk is reported')
check(frozen('P43') == 0, 'frozen: a member in a firefight is left alone')
f2.soldier.worldTransform.trans = V(510, 0, 0)
sent = {}
for _ = 1, 5 do tick(4) end
check(frozen('P42') == 0, 'frozen: moved, watched afresh')
-- a member at its post, as near as the mesh gets it: arrived once is arrived, however long ago
local s_Bots = require('SquadAI/Bots')
local s_State = SL.m_Squads['1:5']
s_Bots:Walk(s_State, f3, V(520, 0, 6))
fire('FunBots:CommandStatus', s_State.Cmd[43].Id, 'done', '1/1 arrived')
f3.soldier.worldTransform.trans = V(520, 0, 0)
sent = {}
local s_Id, s_Clock = s_State.Cmd[43].Id, s_Bots.m_Now
for _ = 1, 100 do s_Bots.m_Now = s_Bots.m_Now + 4; s_Bots:Prune(120.0, SL.m_Squads) end
check(s_Bots:Status(s_Id) == 'done', 'a post held for minutes stays reached')
s_State.Cmd[43] = nil
s_Bots:Prune(120.0, SL.m_Squads)
check(s_Bots:Status(s_Id) == nil, 'the status of an old command is forgotten')
s_Bots.m_Now = s_Clock
for _, q in ipairs({ f1, f2, f3 }) do q.squadId = 0 end

-- kits by role
check(SL:KitFor(1, 1, 1) == 'SquadLeader' and SL:KitFor(2, 1, 1) == 'Medic' and SL:KitFor(3, 1, 1) == 'AutomaticRifleman', 'kits by squad role')

-- executor: an automatic order for the squad goes to the squad leader AI (no fun-bots command), keeps the objective
sent = {}
fire('RMCommander:Order', { id = 9, team = 1, targetKind = 'squad', targetId = 1, kind = 'attack', x = 200, y = 0, z = 0, auto = true })
check(#commands() == 0, 'auto order: no fun-bots command')
check(SL:GetObjective(1, 1).orderId == 9, 'auto order: the objective carries the order id')
-- a squad command tagged sq9: the bot works on order 9
sent = {}
fire('FunBots:BotCommand', 2, 'sq9.123')
check(#sent == 1 and sent[1].name == 'RMCommander:UnitOrder' and sent[1].args[1] == 2 and sent[1].args[2] == 9, 'sq-tagged command -> UnitOrder')
-- a human order for one of the squad's bots takes the squad away from the AI
sent = {}
fire('RMCommander:Order', { id = 10, team = 1, targetKind = 'unit', targetId = 3, kind = 'move', x = 10, y = 0, z = 10 })
check(SL:GetObjective(1, 1) == nil, 'human order: the squad leader AI lets go')
check(#commands(function(c) return c.id == 10 end) == 1, 'human order: one fun-bots command')

-- CommanderAI: a lane of three flags, team 1 owns A, B is active for both, two squads on team 1
player(4, 1, 2, 0, 10, true, true)
player(5, 1, 2, 0, 12, true)
local function state()
	return {
	round = { state = 'InGame' },
	flags = {
		{ id = 1, name = 'A', owner = 1, x = 0, y = 0, z = 0, next = { 2 }, active1 = false, active2 = true },
		{ id = 2, name = 'B', owner = 0, x = 200, y = 0, z = 0, next = { 3 }, active1 = true, active2 = true },
		{ id = 3, name = 'C', owner = 2, x = 400, y = 0, z = 0, next = {}, active1 = false, active2 = false },
	},
	bases = {}, kits = {},
	}
end
-- the human order above: the AI stays out of team 1 for HUMAN_YIELD (150 s)
sent = {}
fire('RMCommander:RMState', state())
tick(9)
for _, e in ipairs(sent) do check(e.name ~= 'RMCommander:AutoOrder', 'commander: yields to the human commander') end
tick(145)
sent = {}
fire('RMCommander:RMState', {
	round = { state = 'InGame' },
	flags = {
		{ id = 1, name = 'A', owner = 1, x = 0, y = 0, z = 0, next = { 2 }, active1 = false, active2 = true },
		{ id = 2, name = 'B', owner = 0, x = 200, y = 0, z = 0, next = { 3 }, active1 = true, active2 = true },
		{ id = 3, name = 'C', owner = 2, x = 400, y = 0, z = 0, next = {}, active1 = false, active2 = false },
	},
	bases = {}, kits = {},
})
tick(9)
local auto = {}
for _, e in ipairs(sent) do if e.name == 'RMCommander:AutoOrder' then auto[e.args[1].targetId] = e.args[1] end end
check(auto[1] and auto[1].kind == 'attack' and auto[1].targetRef == 'B', 'commander: squad 1 attacks B')
check(auto[2] and auto[2].kind == 'defend' and auto[2].targetRef == 'A', 'commander: squad 2 defends A')
check(SL:GetObjective(1, 2).kind == 'defend', 'commander: the squad leader AI has the objective at once')
check(SL:GetObjective(1, 2).threat.x == 200, 'commander: the defenders know where the enemy comes from')

-- logistics: the FOB goes to the last squad of 3 whose leader has supplies (was at a main base), which stays until it
-- is built; without supplies nobody is sent
for _, q in ipairs(players) do q.squadId = 0 end
for l_Squad = 1, 5 do
	for l_Member = 1, (l_Squad == 5 and 1 or 3) do
		player(200 + l_Squad * 10 + l_Member, 1, l_Squad, l_Squad == 3 and 3000 or 1000, l_Member, true, l_Member == 1)
	end
end
local function plan(seconds, bases)
	sent = {}
	for _ = 1, math.floor(seconds / 4 + 0.5) do
		local s_State = state()
		s_State.bases = bases
		fire('RMCommander:RMState', s_State)
		tick(4)
	end
	local fobs = {}
	for _, e in ipairs(sent) do
		if e.name == 'RMCommander:AutoOrder' and e.args[1].team == 1 then
			local o = e.args[1]
			if o.targetRef:find('FOB', 1, true) then fobs[#fobs + 1] = o.targetId end
		end
	end
	return fobs
end
local main = { { team = 1, name = 'Main', x = 3000, y = 0, z = 0 } }
local fobs = plan(9, main)
check(#fobs == 1 and fobs[1] == 3, 'logistics: the squad that has been at a main base')
fire('RMCommander:LogisticsResult', 231.0, 'crates', true, '2 crates')
fire('RMCommander:LogisticsResult', 231.0, 'fob', true, 'placed, building')
for _, q in ipairs(players) do if q.squadId == 3 then q.soldier.worldTransform.trans = V(100, 0, 0) end end
plan(60, main)
check(SL:GetObjective(1, 3).kind == 'fob', 'logistics: stays while it is built')
fire('RMCommander:LogisticsResult', 231.0, 'fob', true, 'built')
fobs = plan(16, main)
check(#fobs == 0 and SL:GetObjective(1, 3).kind ~= 'fob', 'logistics: no supplies, no FOB order')

-- defending: posts towards the enemy, in cover from there
for _, q in ipairs(players) do q.squadId = 0 end
for i = 1, 4 do player(300 + i, 1, 6, 500 + i, 0, true, i == 1) end
SL:SetObjective(1, 6, { kind = 'defend', x = 502, y = 0, z = 0, ref = 'A', threat = { x = 700, y = 0, z = 0 } })
sent = {}
tick(3)
posts = commands(function(c) return c.kind == 'move' and c.targetId > 301 and c.targetId < 310 end)
check(#posts == 3, 'defend: posts ' .. #posts)
for _, c in ipairs(posts) do
	check(c.cover ~= nil and c.cover.x == 700 and math.abs(math.sqrt((c.x - 512) ^ 2 + c.z ^ 2) - 16) < 0.01, 'defend: in cover, 10 m towards the enemy')
end

print = quiet
print('PASS: gather follows, leader routed + members on its trail, leader halts for stragglers, stuck members reported once, renewed leader route, posts + done (defenders in cover), role kits, auto order to the squad leader AI, sq-tagged UnitOrder, human order releases, commander yields then plans attack/defend')
