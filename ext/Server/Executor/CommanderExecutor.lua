-- CommanderExecutor: rm-commander's orders carried out by fun-bots' bots.
--
-- rm-commander (the browser commander, synced through SpacetimeDB) speaks its own event protocol; fun-bots offers
-- generic bot commands (fun-bots ext/Server/BotCommands.lua, listed in its PluginManager.lua). This file only
-- translates between the two, so neither of them knows the other:
--
--   rm-commander -> here  RMCommander:Order (order)         -> FunBots:Command (command)
--                         RMCommander:OrderCancel (id)      -> FunBots:CommandCancel (id)
--   fun-bots -> here      FunBots:CommandStatus (id, s, n)  -> RMCommander:OrderStatus (id, s, n)
--                         FunBots:BotCommand (playerId, id) -> RMCommander:UnitOrder (playerId, id)   0 = free again
--
--   order = { id, team, targetKind = 'squad'|'unit', targetId, kind = 'move'|'attack'|'defend'|'regroup'|'hold'|
--             'release', x, y, z, targetRef, auto }; the command is the same table without targetRef/auto.
--
-- Order ids stay the ids rm-commander picked; only statuses and bot assignments of orders that went through here
-- are passed back (fun-bots' commands from other mods are none of rm-commander's business).
--
-- An automatic order (auto = true: CommanderAI's plan, back from the database) goes to the SquadLeaderAI, which
-- already runs it as the squad's objective and reports its status under the order's id. A human's order takes the
-- squad away from the SquadLeaderAI (a single bot's order: that bot's squad) and goes to fun-bots as a command.
-- The SquadLeaderAI's own commands carry ids 'sq<orderId>.<n>' (SquadAI/Bots.lua): a bot taking one works on that
-- order, which is passed on as its UnitOrder.

local LOG = '[CommanderExecutor] '

local m_SquadLeaderAI = require('SquadAI/SquadLeaderAI')

local CommanderExecutor = class('CommanderExecutor')

---Order ids cross the mod boundary as numbers that may arrive as floats (15.0): normalise once.
local function _Id(p_Id)
	local s_Number = tonumber(p_Id)
	if s_Number == nil then return nil end
	return math.tointeger(s_Number) or math.floor(s_Number)
end

function CommanderExecutor:__init()
	---@type table<integer, boolean> order ids handed to fun-bots
	self.m_Ours = {}
	---@type table<integer, integer> playerId -> order id it carries (ours only)
	self.m_BotOrder = {}

	Events:Subscribe('RMCommander:Order', self, self.OnOrder)
	Events:Subscribe('RMCommander:OrderCancel', self, self.OnCancel)
	Events:Subscribe('FunBots:CommandStatus', self, self.OnCommandStatus)
	Events:Subscribe('FunBots:BotCommand', self, self.OnBotCommand)
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_Ours = {}; p_Self.m_BotOrder = {} end)
end

function CommanderExecutor:OnOrder(p_Order)
	if type(p_Order) ~= 'table' then return end
	local s_Id = _Id(p_Order.id)
	if s_Id == nil then
		print(LOG .. 'an order without an id: ignored')
		return
	end
	self.m_Ours[s_Id] = true
	if p_Order.auto and p_Order.targetKind == 'squad' and p_Order.kind ~= 'release' then
		local s_Objective = m_SquadLeaderAI:GetObjective(p_Order.team, p_Order.targetId)
		if s_Objective ~= nil then
			s_Objective.orderId = s_Id
			m_SquadLeaderAI:SetObjective(p_Order.team, p_Order.targetId, s_Objective)
			Events:Dispatch('RMCommander:OrderStatus', s_Id, 'executing', 'squad leader has it')
			return
		end
		-- no objective here (the squad leader AI lost it, a level change): carried out like a human's order
		print(LOG .. string.format('order %d: automatic, but the squad leader AI has no objective for %s/%s', s_Id,
			tostring(p_Order.team), tostring(p_Order.targetId)))
	elseif not p_Order.auto then
		local s_Squad = p_Order.targetId
		if p_Order.targetKind == 'unit' then
			local s_Player = PlayerManager:GetPlayerById(_Id(p_Order.targetId) or -1)
			s_Squad = s_Player and s_Player.squadId or nil
		end
		if s_Squad ~= nil then m_SquadLeaderAI:Release(p_Order.team, s_Squad) end
	end
	Events:Dispatch('FunBots:Command', {
		id = s_Id,
		team = p_Order.team,
		targetKind = p_Order.targetKind,
		targetId = p_Order.targetId,
		kind = p_Order.kind,
		x = p_Order.x, y = p_Order.y, z = p_Order.z,
	})
end

function CommanderExecutor:OnCancel(p_Id)
	local s_Id = _Id(p_Id)
	if s_Id == nil then return end
	Events:Dispatch('FunBots:CommandCancel', s_Id)
end

function CommanderExecutor:OnCommandStatus(p_Id, p_Status, p_Note)
	local s_Id = _Id(p_Id)
	if s_Id == nil or not self.m_Ours[s_Id] then return end
	Events:Dispatch('RMCommander:OrderStatus', s_Id, p_Status, p_Note or '')
end

function CommanderExecutor:OnBotCommand(p_PlayerId, p_Id)
	local s_Player = _Id(p_PlayerId)
	if s_Player == nil then return end
	local s_Id = _Id(p_Id) or 0
	-- the squad leader AI's own command: the order it works for (0: none)
	if type(p_Id) == 'string' then s_Id = _Id(p_Id:match('^sq(%d+)%.')) or 0 end
	if s_Id ~= 0 and self.m_Ours[s_Id] then
		if self.m_BotOrder[s_Player] == s_Id then return end
		self.m_BotOrder[s_Player] = s_Id
		Events:Dispatch('RMCommander:UnitOrder', s_Player, s_Id)
	elseif self.m_BotOrder[s_Player] ~= nil then
		-- free again, or taken by another mod's command: no rm-commander order any more
		self.m_BotOrder[s_Player] = nil
		Events:Dispatch('RMCommander:UnitOrder', s_Player, 0)
	end
end

return CommanderExecutor()
