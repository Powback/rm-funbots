-- Bots: what SquadAI needs to know about fun-bots' bots and how it moves them, all through the engine (players,
-- soldiers: every mod's Lua state sees them) and fun-bots' cross-mod API (FunBots:Command, listed at the top of
-- fun-bots' ext/Server/PluginManager.lua). Nothing here reads fun-bots' internal bot state.
--
--   Bots:Now()                      game seconds (summed UpdateManager deltaTime), not wall time
--   Bots:IsBot(player)              fun-bots' bots are players without an online id
--   Bots:Members(team, squad)       the squad's bots (all, alive), sorted by player id
--   Bots:Walk / Form / Follow / Hold / Release(state, player, ...)   one FunBots:Command for one bot
--   Bots:Fire(state, player, targetId, seconds)   covering fire beside the bot's current command
--   Bots:Enter / Drive / Exit(state, player, ...)   vehicles; Bots:Seat(player): the vehicle and seat it is in
--   Bots:Status(id)                 the last FunBots:CommandStatus of a command sent from here
--   Bots:State(player)              fun-bots' last FunBots:BotState row for the bot (state, how it moves, speed, whom
--                                   it shoots at, ...: fields in fun-bots' BotStatePublisher), or nil
--
-- Command ids are strings 'sq<orderId>.<n>': CommanderExecutor maps them back to rm-commander's order (orderId 0 =
-- none), so the browser shows which order a bot works on while the squad leader AI moves it.

local Bots = class('SquadBots')

local STATE_EVERY = 1.0   -- game s between fun-bots' BotState samples
local STATE_RENEW = 10.0  -- game s between two asks (fun-bots stops 30 s after the last one)

function Bots:__init()
	self.m_Now = 0.0
	self.m_Seq = 0
	self.m_Status = {} -- command id -> { Status, Note, At }
	self.m_State = {}  -- player id -> fun-bots' last BotState row (+ At)
	self.m_StateAsked = -1000.0
	-- No events to other mods while a map loads: they wait for each mod's lock, the loading thread holds one of them and
	-- wants ours, and the server hangs for good (28 December 2026).
	self.m_LevelUp = (SharedUtils:GetLevelName() or '') ~= ''
	Events:Subscribe('Level:Loaded', self, function(p_Self) p_Self.m_LevelUp, p_Self.m_StateAsked = true, -1000.0 end)
	Events:Subscribe('UpdateManager:Update', self, function(p_Self, p_DeltaTime, p_Pass)
		if p_Pass ~= UpdatePass.UpdatePass_PostFrame then return end
		p_Self.m_Now = p_Self.m_Now + p_DeltaTime
		-- fun-bots' per-bot state sample, once a game second (its lease ends 30 s after the last ask)
		if p_Self.m_LevelUp and p_Self.m_Now - p_Self.m_StateAsked > STATE_RENEW then
			p_Self.m_StateAsked = p_Self.m_Now
			Events:Dispatch('FunBots:BotStateMode', STATE_EVERY)
		end
	end)
	Events:Subscribe('FunBots:CommandStatus', self, self.OnCommandStatus)
	Events:Subscribe('FunBots:BotState', self, self.OnBotState)
	Events:Subscribe('FunBots:Ready', self, function(p_Self) p_Self.m_StateAsked = -1000.0 end)
	Events:Subscribe('Level:Destroy', self, function(p_Self) p_Self.m_LevelUp = false; p_Self.m_Status = {}; p_Self.m_State = {} end)
end

function Bots:OnBotState(p_Rows)
	if type(p_Rows) ~= 'table' then return end
	for _, l_Row in ipairs(p_Rows) do
		if type(l_Row) == 'table' and l_Row.p ~= nil then
			l_Row.At = self.m_Now
			self.m_State[self:Int(l_Row.p)] = l_Row
		end
	end
end

---fun-bots' last state row for a bot (no older than 5 game s), or nil.
function Bots:State(p_Player)
	local s_Row = p_Player and self.m_State[p_Player.id]
	if s_Row == nil or self.m_Now - s_Row.At > 5.0 then return nil end
	return s_Row
end

function Bots:Now()
	return self.m_Now
end

---@param p_Player Player|nil
function Bots:IsBot(p_Player)
	return p_Player ~= nil and p_Player.onlineId == 0
end

---Ids cross mod boundaries as floats (3.0): integers again.
function Bots:Int(p_Value)
	local s_Number = tonumber(p_Value) or 0
	return math.tointeger(s_Number) or math.floor(s_Number)
end

function Bots:Alive(p_Player)
	return p_Player ~= nil and p_Player.soldier ~= nil and p_Player.soldier.isAlive
end

---Where he is. In a vehicle that is the vehicle: his soldier's transform stays where he got in.
function Bots:Pos(p_Player)
	local s_Soldier = p_Player and p_Player.soldier
	if s_Soldier == nil then return nil end
	local s_Vehicle = p_Player.controlledControllable
	if s_Vehicle ~= nil then
		local s_Ok, s_Pos = pcall(function()
			return not s_Vehicle:Is('ServerSoldierEntity') and s_Vehicle.transform.trans or nil
		end)
		if s_Ok and s_Pos ~= nil then return s_Pos end
	end
	return s_Soldier.worldTransform.trans
end

---Distance on the map (x/z): an objective's height is a flag's, the squad stands on whatever floor is there.
function Bots:Flat(p_A, p_B)
	return math.sqrt((p_A.x - p_B.x) ^ 2 + (p_A.z - p_B.z) ^ 2)
end

---The squad's bots: all of them and the alive ones, sorted by player id.
---@return Player[], Player[]
function Bots:Members(p_Team, p_Squad)
	local s_All, s_Alive = {}, {}
	for _, l_Player in pairs(PlayerManager:GetPlayersBySquad(p_Team, p_Squad)) do
		if self:IsBot(l_Player) then
			s_All[#s_All + 1] = l_Player
			if self:Alive(l_Player) then s_Alive[#s_Alive + 1] = l_Player end
		end
	end
	table.sort(s_All, function(a, b) return a.id < b.id end)
	table.sort(s_Alive, function(a, b) return a.id < b.id end)
	return s_All, s_Alive
end

---The squads of a team that have at least one bot, sorted.
function Bots:Squads(p_Team)
	local s_Ids, s_Seen = {}, {}
	for _, l_Player in pairs(PlayerManager:GetPlayersByTeam(p_Team)) do
		if self:IsBot(l_Player) and l_Player.squadId > 0 and not s_Seen[l_Player.squadId] then
			s_Seen[l_Player.squadId] = true
			s_Ids[#s_Ids + 1] = l_Player.squadId
		end
	end
	table.sort(s_Ids)
	return s_Ids
end

function Bots:EnemyNear(p_Team, p_Position, p_Range)
	local s_Best, s_BestDistance = nil, p_Range
	for _, l_Player in pairs(PlayerManager:GetPlayers()) do
		if l_Player.teamId ~= p_Team and l_Player.teamId ~= 0 and self:Alive(l_Player) then
			local s_D = self:Pos(l_Player):Distance(p_Position)
			if s_D <= s_BestDistance then s_Best, s_BestDistance = l_Player, s_D end
		end
	end
	return s_Best, s_BestDistance
end

-- ─── commands ───────────────────────────────────────────────────────────────

---Is it a real point? A NaN out of some calculation must never become the place a bot walks to or aims at.
local function _IsPoint(p_Point)
	for _, l_Axis in ipairs({ 'x', 'y', 'z' }) do
		local s_Value = p_Point[l_Axis]
		if s_Value == nil and l_Axis == 'y' then s_Value = 0 end -- a point on the map
		if type(s_Value) ~= 'number' or s_Value ~= s_Value or math.abs(s_Value) == math.huge then return false end
	end
	return true
end

---Send one FunBots:Command for one bot and remember it as the bot's current command in p_State.Cmd. Without a real
---point nothing is sent, the bot keeps the command it has.
function Bots:_Send(p_State, p_Player, p_Kind, p_Target, p_Extra)
	if p_Target ~= nil and not _IsPoint(p_Target) or p_Extra ~= nil and p_Extra.cover ~= nil and not _IsPoint(p_Extra.cover) then
		if not self.m_BadPoint then
			self.m_BadPoint = true
			print('[Bots] a ' .. p_Kind .. ' command without a real position was not sent (logged once)')
		end
		return nil
	end
	self.m_Seq = self.m_Seq + 1
	local s_Id = string.format('sq%d.%d', self:Int(p_State.OrderId or 0), self.m_Seq)
	local s_Command = { id = s_Id, team = p_State.Team, targetKind = 'unit', targetId = p_Player.id, kind = p_Kind, quiet = true }
	if p_Target ~= nil then s_Command.x, s_Command.y, s_Command.z = p_Target.x, p_Target.y, p_Target.z end
	for l_Key, l_Value in pairs(p_Extra or {}) do s_Command[l_Key] = l_Value end
	p_State.Cmd[p_Player.id] = { Id = s_Id, Kind = p_Kind, Target = p_Target, At = self.m_Now, Leader = s_Command.leader,
		Direct = s_Command.direct }
	Events:Dispatch('FunBots:Command', s_Command)
	return s_Id
end

---Route a bot over the nav-mesh to p_Target (fun-bots routes, reroutes around stuck connections and holds there).
---p_Options: more fields of the command (cover, manoeuvre, pinned: fun-bots' BotCommands).
function Bots:Walk(p_State, p_Player, p_Target, p_Options)
	return self:_Send(p_State, p_Player, 'move', p_Target, p_Options)
end

---Covering fire at a player for some seconds. Not a movement: the bot keeps its current command.
function Bots:Fire(p_State, p_Player, p_TargetId, p_Seconds)
	self.m_Seq = self.m_Seq + 1
	local s_Id = string.format('sq%d.%d', self:Int(p_State.OrderId or 0), self.m_Seq)
	Events:Dispatch('FunBots:Command', { id = s_Id, team = p_State.Team,
		targetKind = 'unit', targetId = p_Player.id, kind = 'fire', at = p_TargetId, seconds = p_Seconds, quiet = true })
	return s_Id
end

---Straight to a point a few metres away (a formation slot): no route.
function Bots:Form(p_State, p_Player, p_Target)
	return self:_Send(p_State, p_Player, 'move', p_Target, { direct = true })
end

---Follow p_Leader on its trail (fun-bots' own following). Sent once per leader.
function Bots:Follow(p_State, p_Player, p_Leader)
	local s_Cmd = p_State.Cmd[p_Player.id]
	if s_Cmd ~= nil and s_Cmd.Kind == 'follow' and s_Cmd.Leader == p_Leader.id then return end
	return self:_Send(p_State, p_Player, 'follow', nil, { leader = p_Leader.id })
end

---Hold where it stands. Sent once until another command.
function Bots:Hold(p_State, p_Player)
	local s_Cmd = p_State.Cmd[p_Player.id]
	if s_Cmd ~= nil and s_Cmd.Kind == 'hold' then return end
	return self:_Send(p_State, p_Player, 'hold')
end

---Into a vehicle it stands at (the first free seat, the wheel first), out of it, and to a point as its driver.
function Bots:Enter(p_State, p_Player, p_VehicleId)
	return self:_Send(p_State, p_Player, 'enter', nil, { vehicle = p_VehicleId })
end

function Bots:Exit(p_State, p_Player)
	return self:_Send(p_State, p_Player, 'exit')
end

---p_Near: metres from the point where the vehicle already stops (nil: as near as it gets).
function Bots:Drive(p_State, p_Player, p_Target, p_Near)
	return self:_Send(p_State, p_Player, 'drive', p_Target, { near = p_Near })
end

---The vehicle a player sits in and the seat (0 = the driver's), or nil.
function Bots:Seat(p_Player)
	local s_Vehicle = p_Player.controlledControllable
	if p_Player.soldier == nil or s_Vehicle == nil or s_Vehicle:Is('ServerSoldierEntity') then return nil end
	return s_Vehicle, p_Player.controlledEntryId
end

---Back to fun-bots' own AI.
function Bots:Release(p_State, p_Player)
	if p_State.Cmd[p_Player.id] == nil then return end
	self:_Send(p_State, p_Player, 'release')
	p_State.Cmd[p_Player.id] = nil
end

function Bots:OnCommandStatus(p_Id, p_Status, p_Note)
	if type(p_Id) ~= 'string' or p_Id:sub(1, 2) ~= 'sq' then return end
	self.m_Status[p_Id] = { Status = p_Status, Note = p_Note, At = self.m_Now }
end

---The last status of a command sent from here: 'executing' | 'done' | 'failed', or nil (none yet).
function Bots:Status(p_Id)
	local s_Status = p_Id and self.m_Status[p_Id]
	return s_Status and s_Status.Status or nil, s_Status and s_Status.Note or nil
end

---Forget statuses older than p_Age game seconds (called now and then), but not of a command a bot still has: one that
---had held its post for three minutes counted as not arrived, and as frozen.
---@param p_Squads table<any, { Cmd: table<integer, { Id: string }> }>
function Bots:Prune(p_Age, p_Squads)
	local s_Kept = {}
	for _, l_State in pairs(p_Squads) do
		for _, l_Cmd in pairs(l_State.Cmd) do s_Kept[l_Cmd.Id] = true end
	end
	for l_Id, l_Status in pairs(self.m_Status) do
		if self.m_Now - l_Status.At > p_Age and not s_Kept[l_Id] then self.m_Status[l_Id] = nil end
	end
end

if g_SquadBots == nil then
	g_SquadBots = Bots()
end

return g_SquadBots
