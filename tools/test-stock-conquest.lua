-- The AI commander on a normal Conquest round without RealityMod (SquadAI/StockConquest.lua): who can attack which flag.
--   lua tools/test-stock-conquest.lua
local HERE = arg and arg[0] and arg[0]:match('^(.*)/tools/[^/]+$') or '.'
function class() local c = {}; c.__index = c
	return setmetatable(c, { __call = function(cls, ...) local o = setmetatable({}, cls); if o.__init then o:__init(...) end; return o end }) end
local subs, now, states = {}, 0.0, {}
Events = { Subscribe = function(_, name, obj, fn) subs[name] = function(...) return fn(obj, ...) end end }
UpdatePass = { UpdatePass_PostFrame = 1 }
package.preload['SquadAI/Bots'] = function() return { Now = function() return now end } end
package.preload['SquadAI/CommanderAI'] = function() return { OnRMState = function(_, s) states[#states + 1] = s end } end
local points = {}
EntityManager = { GetIterator = function() local i = 0; return { Next = function() i = i + 1; return points[i] end } end }
CapturePointEntity = function(e) return e end
CapturePointEntityData = function(d) return d end
local function point(name, x, team, hq) return { name = name, team = team, isControlled = team ~= 0, data = { capturableType = hq and 1 or 0 },
	transform = { trans = { x = x, y = 0, z = 0 } } } end
print = (function(p) return function(s) if not tostring(s):match('^%[') then p(s) end end end)(print)
dofile(HERE .. '/ext/Server/SquadAI/StockConquest.lua')
local function update() now = now + 1.1; subs['UpdateManager:Update'](1.1, 1); return states[#states] end

points = { point('C', 300, 2), point('US', 0, 1, true), point('A', 100, 1), point('RU', 400, 2, true), point('B', 200, 0) }
local s = update()
assert(s.flags[1].name == 'A' and s.flags[2].name == 'B' and s.flags[3].name == 'C', 'in a row from base to base')
assert(s.flags[2].active1 and s.flags[2].active2 and not s.flags[1].active2 and not s.flags[3].active1, 'both teams go for the middle')
assert(#s.bases == 2 and s.hasFobs == false and s.round.state == 'InGame', 'bases, no FOBs')
points[5].team, points[5].isControlled = 1, true
s = update()
assert(s.flags[3].active1 and s.flags[2].active2, 'the middle is taken: team 1 goes on, team 2 wants it back')

local n = #states
subs['RMCommander:RMState']({}); update()
assert(#states == n, 'silent while RealityMod publishes')
now = now + 10; update()
assert(#states == n + 1, 'back when it stopped')
points = { point('US', 0, 1, true) }; update()
assert(#states == n + 1, 'no flags, no state')
print('PASS: the AI commander gets the flags of a normal Conquest round')
