-- What rm-funbots tells fun-bots (Executor/RMSpawn.lua): the squad size, gadget aliases and vehicle seats, when it loads
-- and again whenever fun-bots does; nothing on a server without RealityMod.  tools/lua54 tools/test-setup.lua
local HERE = arg and arg[0] and arg[0]:match('^(.*)/tools/[^/]+$') or '.'
function class() local c = {}; c.__index = c
	return setmetatable(c, { __call = function(cls, ...) local o = setmetatable({}, cls); if o.__init then o:__init(...) end; return o end }) end
local subs, sent = {}, {}
Events = {
	Subscribe = function(_, name, obj, fn) subs[name] = function(...) return fn(obj, ...) end end,
	Dispatch = function(_, name, ...) sent[#sent + 1] = { name = name, args = { ... } } end,
}
local mods = { 'OK', 'fun-bots', 'RealityMod', 'rm-funbots' }
RCON = { SendCommand = function(_, name) assert(name == 'modList.List'); return mods end }
package.preload['SquadAI/SquadLeaderAI'] = function() return {} end
local SOURCE = HERE .. '/ext/Server/Executor/RMSpawn.lua'
dofile(SOURCE)
local function count(name) local n, a = 0, nil; for _, e in ipairs(sent) do if e.name == name then n, a = n + 1, e.args end end; return n, a end
for _, l_Event in ipairs({ 'Extension:Loaded', 'FunBots:Ready' }) do
	sent = {}
	assert(subs[l_Event] ~= nil, 'listens to ' .. l_Event)
	subs[l_Event]()
	local n, args = count('FunBots:SquadSize')
	assert(n == 1 and args[1] == 7, l_Event .. ': seven bots a squad, the eighth place is a human leader\'s')
	assert(count('FunBots:WeaponAliases') == 1 and count('FunBots:VehicleSeats') > 0, l_Event .. ': aliases and seats')
end

-- without RealityMod: fun-bots keeps its squads of four and its own seats
mods = { 'OK', 'fun-bots', 'rm-funbots' }
dofile(SOURCE)
sent = {}
subs['Extension:Loaded'](); subs['FunBots:Ready']()
assert(count('FunBots:SquadSize') == 0 and count('FunBots:VehicleSeats') == 0, 'a stock server gets no RealityMod setup')
-- RealityMod under another folder name shows by its state: sent once, then only when fun-bots loads again
subs['RMCommander:RMState']({}); subs['RMCommander:RMState']({})
assert(count('FunBots:SquadSize') == 1, 'the first RealityMod state sends it once')
subs['FunBots:Ready']()
assert(count('FunBots:SquadSize') == 2, 'and again when fun-bots loads')
print('PASS: squad size, aliases and seats go to fun-bots with RealityMod, on load and when fun-bots loads again; not without it')
