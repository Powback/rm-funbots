-- Deterministic test for SquadAI/LauncherHunt through the loaded SquadLeaderAI, against a fake engine: unseen armour is
-- left alone; seen, the launcher bot goes to a spot with a clear line, fires, tries another spot without one, and comes
-- back to its squad when the vehicle is gone.
--   tools/lua54 tools/test-squad-launcher.lua   (vu-devenv: ./dev lua run tools/test-squad-launcher.lua)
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

-- the ground is at y 0; a wall across x = wall blocks every line through it
local wall = nil
RaycastManager.CollisionRaycast = function(_, a, b)
	if a.x == b.x and a.z == b.z then return { { position = V(a.x, 0, a.z) } } end
	if wall ~= nil and (a.x - wall) * (b.x - wall) < 0 then return { { position = V(wall, 1, a.z) } } end
	return {}
end
local function hunts(kind)
	local l = {}
	for _, e in ipairs(sent) do local c = e.args[1]; if e.name == 'FunBots:Command' and c.targetId == 4 and c.kind == kind then l[#l + 1] = c end end
	return l
end
local kits = { [4] = 'LightAntiTank' }
for i = 1, 5 do player(i, 1, 1, i, 0, true, i == 1); kits[i] = kits[i] or 'Rifleman' end
fire('RMCommander:RMState', { kits = kits })
SL:SetObjective(1, 1, { kind = 'attack', x = 900, y = 0, z = 900, ref = 'A', orderId = 6 })
local tank = vehicle(9, 300, 0, 'T90')
tick(20)
check(logs('goes after') == 0, 'nobody in it')
local crew = player(20, 2, 1, 300, 0, true, true)
crew.controlledControllable, crew.controlledEntryId, tank.seats[0] = tank, 0, crew
wall = 150
tick(20)
check(logs('goes after') == 0, 'nobody sees it')
wall = nil
sent, done = {}, 0
tick(8)
check(logs('goes after a t90 29') == 1, 'seen: ' .. tostring(logged[#logged]))
local walk = hunts('move')
local spot = walk[#walk]
check(spot ~= nil, 'has a way')
local d = math.sqrt((spot.x - 300) ^ 2 + spot.z ^ 2)
check(d >= 70 and d <= 130, 'a firing spot: ' .. d)
check(#hunts('fire') == 0, 'too far to fire')
-- there, but a wall between: another spot after a while
players[4].soldier.worldTransform.trans = V(spot.x, 0, spot.z)
wall = 290
tick(1)
fire('FunBots:CommandStatus', spot.id, 'done', '')
local before = #hunts('move')
for _, p in ipairs(players) do if p.id <= 3 then p.soldier.worldTransform.trans = V(295, 0, p.id) end end -- mates see it
tick(20)
check(#hunts('fire') == 0, 'no rocket into a wall')
wall = nil
tick(12)
check(#hunts('move') > before, 'another spot')
check(#hunts('fire') >= 1 and hunts('fire')[1].at == 20, 'fires at the driver')
-- the squad's own orders do not reach it meanwhile
sent, done = {}, 0
tick(6)
check(#hunts('follow') == 0, 'left alone')
-- the crew leaves: over, back to the squad
tank.seats[0], crew.controlledControllable = nil, nil
table.remove(players)
tick(4)
check(logs('launcher hunt ends') == 1, 'over')
tick(30)
check(#hunts('follow') + #hunts('move') > 0, 'back with its squad')
for _, l in ipairs(logged) do check(not l:find('ERROR', 1, true), l) end
print = quiet
print('PASS: launcher hunt: only crewed armour somebody sees, a spot 70-130 m from it, no rocket into a wall, fires, back to the squad')
