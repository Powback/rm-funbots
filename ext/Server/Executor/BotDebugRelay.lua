-- BotDebugRelay: rm-commander's debug view of the bots (routes, targets, shoot targets) from fun-bots.
--
--   RMCommander:BotDebugMode (routes, targets) -> FunBots:DebugMode (routes, targets)
--   FunBots:BotDebug (rows as json)            -> RMCommander:BotDebug (rows as json)
--
-- fun-bots publishes only while asked and stops 15 s after the last ask; rm-commander's bridge re-sends the mode
-- every few seconds, and every ask goes through here. A row's command tag is fun-bots' ('cmd<id>'); rm-commander's
-- view knows its orders as 'rmc<id>', so that prefix is renamed (the ids are rm-commander's own order ids).

local BotDebugRelay = class('BotDebugRelay')

function BotDebugRelay:__init()
	Events:Subscribe('RMCommander:BotDebugMode', self, self.OnMode)
	Events:Subscribe('FunBots:BotDebug', self, self.OnRows)
end

function BotDebugRelay:OnMode(p_Routes, p_Targets)
	Events:Dispatch('FunBots:DebugMode', p_Routes == true, p_Targets == true)
end

function BotDebugRelay:OnRows(p_Rows)
	if type(p_Rows) == 'string' then
		Events:Dispatch('RMCommander:BotDebug', (p_Rows:gsub('"cmd(%d+)"', '"rmc%1"')))
		return
	end
	-- a fun-bots from before the text
	if type(p_Rows) ~= 'table' then return end
	for _, l_Row in ipairs(p_Rows) do
		if type(l_Row) == 'table' and type(l_Row.c) == 'string' then
			l_Row.c = l_Row.c:gsub('^cmd(%d+)$', 'rmc%1')
		end
	end
	Events:Dispatch('RMCommander:BotDebug', p_Rows)
end

return BotDebugRelay()
