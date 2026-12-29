-- While a map loads the plugin must not send events to other mods: the server can hang (every mod has its own lock).
-- lua tools/test-load-quiet.lua
local HERE = arg[0]:match('^(.*)/tools/') or '.'
function class() local c = {}; c.__index = c; return setmetatable(c, { __call = function(k, ...) local o = setmetatable({}, k); if o.__init then o:__init(...) end; return o end }) end
UpdatePass = { UpdatePass_PostFrame = 1 }
local level, subs, sent = nil, {}, 0
SharedUtils = { GetLevelName = function() return level end }
Events = {
	Subscribe = function(_, name, obj, fn) subs[name] = subs[name] or {}; table.insert(subs[name], function(...) return fn(obj, ...) end) end,
	Dispatch = function(_, name) if name == 'FunBots:BotStateMode' then sent = sent + 1 end end,
}
local function fire(name, ...) for _, f in ipairs(subs[name] or {}) do f(...) end end
local function run(seconds) for _ = 1, seconds do fire('UpdateManager:Update', 1.0, 1) end end
dofile(HERE .. '/ext/Server/SquadAI/Bots.lua')
run(60); assert(sent == 0, 'sent before the first map was loaded')
fire('Level:Loaded'); run(1); assert(sent == 1, 'does not ask right after loading')
run(25); assert(sent >= 3, 'does not renew in the round')
sent = 0; fire('Level:Destroy'); run(120); assert(sent == 0, 'sent while the next map loads')
fire('Level:Loaded'); run(1); assert(sent == 1, 'does not ask again on the next map')
print('PASS load-quiet')
