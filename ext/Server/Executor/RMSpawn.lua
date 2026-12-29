-- RMSpawn: fun-bots' bots spawn through RealityMod while RealityMod runs.
--
-- While RealityMod publishes its state (RMCommander:RMState, once a second, through rm-commander's bridge), its
-- CommanderSpawner is there to answer, so the bots' soldiers come out of RM's own spawn flow (kits, spawn points,
-- magazines) instead of fun-bots'. Without RealityMod nothing changes: no state, no lease, fun-bots spawns.
--
--   RMCommander:RMState                  -> FunBots:SpawnExternally ('rm-funbots', LEASE)   renewed every state
--   FunBots:SpawnRequested (pid, t, s)   -> RMCommander:SpawnBot (pid, kit)
--   RMCommander:SpawnBotResult (pid, ok) -> FunBots:SpawnResult (pid, ok, text)   fun-bots reads the weapons back
--   FunBots:BotLoadout (pid, summary)    -> one log line per distinct kit + loadout
--
-- RealityMod's kits hand out gadgets under asset names fun-bots lists under other names: they go to fun-bots as
-- weapon aliases (FunBots:WeaponAliases), and its armour has a driver without a gun (FunBots:VehicleSeats).
-- fun-bots fills squads of four: RealityMod's are bigger (FunBots:SquadSize). All sent on load and again whenever fun-bots (re)loads
-- (FunBots:Ready), but only with RealityMod on the server: a stock squad has four places (the bots sent there after that
-- ended up in no squad), and the driver of stock armour does have a gun.

local LOG = '[CommanderExecutor] '

local m_SquadLeaderAI = require('SquadAI/SquadLeaderAI')

-- set false to let fun-bots spawn the bots even while RealityMod runs
local SPAWN_THROUGH_REALITYMOD = true
-- seconds a lease holds without the next RMState (RM sends one a second)
local LEASE = 5.0

-- RealityMod's asset names (leaf without U_) -> fun-bots' weapon names
local WEAPON_ALIASES = { MedicBag = 'Medkit', Defibrillator = 'Defib', AmmoBag = 'Ammobag', RepairTool = 'Repairtool' }

-- RealityMod's armour: the driver only drives, the gunner next to him has the stock driver's gun, the commander the stock
-- second seat's. Taken for the stock vehicles, the driver stopped to fire a gun he does not have and nobody used the
-- real one: an IFV stood 60 m from the enemy for four minutes without a shot.
local CREW_SEATS = { 0, 1, 2 }
local ARMOUR = { 'LAV25', 'LAV25_Paradrop', 'BTR90', 'BMP2', 'BMP2_Paradrop', 'T90', 'M1Abrams' }

-- RealityMod's squads have 8 places: one is left for a human squad leader
local SQUAD_SIZE = 7

local RMSpawn = class('RMSpawn')

function RMSpawn:__init()
	self.m_Kits = {}
	self.m_Asked = {} -- playerId -> the kit asked for at its last spawn (its squad role)
	self.m_Logged = {}
	self.m_Refusals = {}
	self.m_IsSetUp = false

	Events:Subscribe('Extension:Loaded', self, self.SendSetup)
	Events:Subscribe('FunBots:Ready', self, self.SendSetup)
	Events:Subscribe('RMCommander:RMState', self, self.OnRMState)
	Events:Subscribe('FunBots:SpawnRequested', self, self.OnSpawnRequested)
	Events:Subscribe('RMCommander:SpawnBotResult', self, self.OnSpawnBotResult)
	Events:Subscribe('FunBots:BotLoadout', self, self.OnBotLoadout)
end

---@return boolean
local function _HasRealityMod()
	for _, l_Name in ipairs(RCON:SendCommand('modList.List') or {}) do
		if tostring(l_Name):lower() == 'realitymod' then return true end
	end
	return false
end

function RMSpawn:SendSetup()
	if not self.m_IsSetUp and not _HasRealityMod() then return end
	self.m_IsSetUp = true
	Events:Dispatch('FunBots:WeaponAliases', WEAPON_ALIASES)
	Events:Dispatch('FunBots:SquadSize', SQUAD_SIZE)
	for _, l_Name in ipairs(ARMOUR) do Events:Dispatch('FunBots:VehicleSeats', l_Name, CREW_SEATS) end
end

function RMSpawn:OnRMState(p_State)
	if type(p_State) == 'table' and type(p_State.kits) == 'table' then self.m_Kits = p_State.kits end
	-- it runs, whatever its folder is called
	if not self.m_IsSetUp then
		self.m_IsSetUp = true
		self:SendSetup()
	end
	if SPAWN_THROUGH_REALITYMOD then
		Events:Dispatch('FunBots:SpawnExternally', 'rm-funbots', LEASE)
	end
end

function RMSpawn:OnSpawnRequested(p_PlayerId, p_TeamId, p_SquadId)
	-- the kit is the bot's role in its squad (SquadLeaderAI); RealityMod applies its kit limits to it
	local s_Kit = m_SquadLeaderAI:KitFor(p_PlayerId, p_TeamId, p_SquadId)
	self.m_Asked[math.tointeger(tonumber(p_PlayerId) or -1) or -1] = s_Kit
	Events:Dispatch('RMCommander:SpawnBot', p_PlayerId, s_Kit)
end

function RMSpawn:OnSpawnBotResult(p_PlayerId, p_Ok, p_Text)
	Events:Dispatch('FunBots:SpawnResult', p_PlayerId, p_Ok == true, p_Text)
	if p_Ok then
		-- RealityMod answers '<kit it gave> at <spawn point>'. Its kit rules may refuse the role's kit and keep the
		-- default (Rifleman): e.g. AutomaticRifleman and LightAntiTank need >= 4 players in the squad. One line per
		-- asked -> given pair and squad size, so the read-back below is explained.
		local s_Id = math.tointeger(tonumber(p_PlayerId) or -1) or -1
		local s_Asked = self.m_Asked[s_Id]
		local s_Given = tostring(p_Text or ''):match('^(%S+) at ')
		if s_Asked ~= nil and s_Given ~= nil and s_Given ~= s_Asked then
			local s_Player = PlayerManager:GetPlayerById(s_Id)
			local s_Count = s_Player and #PlayerManager:GetPlayersBySquad(s_Player.teamId, s_Player.squadId) or -1
			local s_Key = s_Asked .. '>' .. s_Given .. '/' .. s_Count
			if not self.m_Logged[s_Key] then
				self.m_Logged[s_Key] = true
				print(LOG .. string.format('kit asked %s, RealityMod gave %s (squad of %d)', s_Asked, s_Given, s_Count))
			end
		end
		return
	end
	-- one log line per distinct refusal reason, not one per bot per retry
	local s_Text = tostring(p_Text)
	if self.m_Refusals[s_Text] then return end
	self.m_Refusals[s_Text] = true
	print(LOG .. 'RealityMod refused a bot spawn: ' .. s_Text)
end

function RMSpawn:OnBotLoadout(p_PlayerId, p_Summary)
	-- the kit asked for (RealityMod's own kit name reaches RMState only a second later)
	local s_Kit = self.m_Asked[math.tointeger(tonumber(p_PlayerId) or -1) or -1] or self.m_Kits[p_PlayerId]
		or self.m_Kits[tostring(p_PlayerId)] or '?'
	-- one line per distinct loadout (kits differ), not one per spawn
	local s_Key = tostring(s_Kit) .. ' | ' .. tostring(p_Summary)
	if self.m_Logged[s_Key] then return end
	self.m_Logged[s_Key] = true
	print(LOG .. 'weapons read from a RealityMod soldier (kit asked: ' .. tostring(s_Kit) .. '): ' .. tostring(p_Summary))
end

return RMSpawn()
