-- The combat engineer of a squad at a weapon cache (Insurgency): he walks up to it and plants his C4, the squad covers him.
--
-- A bot has no hands for RealityMod's C4, so he asks RealityMod like the medic and the squad leader do:
--   out  RMCommander:PlantC4 (playerId, cacheId)
--   in   RMCommander:LogisticsResult (playerId, 'c4', ok, text)    -- it has the rules: kit, distance, time
-- The state is p_State.Demolition, by player id.

local m_Bots = require('SquadAI/Bots')

local START_RANGE = 40.0  -- metres from the cache: from here he goes on his own
local PLANT_RANGE = 2.5   -- metres: RealityMod wants him this near
local PLANT_HEIGHT = 2.0
local WALK_EVERY = 10.0   -- seconds between two routes
local ASK_EVERY = 5.0     -- seconds between two asks
local FUSE_WAIT = 40.0    -- seconds he stays out of it after RealityMod said yes; the cache is gone by then
local KIT = 'CombatEngineer'

local Demolition = class('SquadDemolition')

---@param p_Kit string
function Demolition:HasC4(p_Kit)
	return p_Kit == KIT
end

function Demolition:KitName()
	return KIT
end

---The bot that plants for the squad, or nil: it has its orders, the rest of the squad goes on without it.
---@param p_Objective table .cache: the cache's id
---@param p_Alive Player[]
---@param p_Busy fun(p_Bot: Player): boolean
---@param p_Kit fun(p_Bot: Player): string
---@return Player|nil
function Demolition:Update(p_State, p_Objective, p_Alive, p_Busy, p_Kit, p_Now)
	local s_Job = p_State.Demolition
	local s_Bot = nil
	if p_Objective.cache ~= nil then
		for _, l_Bot in ipairs(p_Alive) do
			if self:HasC4(p_Kit(l_Bot)) and not p_Busy(l_Bot) and m_Bots:Seat(l_Bot) == nil then s_Bot = l_Bot break end
		end
	end
	if s_Job ~= nil and (s_Bot == nil or s_Job.Bot ~= s_Bot.id or s_Job.Cache ~= p_Objective.cache) then
		p_State.Placed[s_Job.Bot] = nil -- his place in the squad again
		p_State.Demolition, s_Job = nil, nil
	end
	if s_Bot == nil then return nil end
	local s_Here, s_Cache = m_Bots:Pos(s_Bot), Vec3(p_Objective.x, p_Objective.y or 0, p_Objective.z)
	local s_Distance = m_Bots:Flat(s_Here, s_Cache)
	if s_Job == nil then
		if not (s_Distance <= START_RANGE) then return nil end
		s_Job = { Bot = s_Bot.id, Cache = p_Objective.cache, WalkAt = -1000.0, AskAt = -1000.0, PlantedAt = nil }
		p_State.Demolition = s_Job
		print(string.format('[Demolition] squad %d/%d: %s goes to cache %d with C4', p_State.Team, p_State.Squad, s_Bot.name, s_Job.Cache))
	end
	if s_Job.PlantedAt ~= nil then
		if p_Now - s_Job.PlantedAt <= FUSE_WAIT then return s_Bot end
		s_Job.PlantedAt = nil
	end
	if s_Distance <= PLANT_RANGE and math.abs(s_Here.y - s_Cache.y) <= PLANT_HEIGHT then
		m_Bots:Hold(p_State, s_Bot)
		if p_Now - s_Job.AskAt >= ASK_EVERY then
			s_Job.AskAt = p_Now
			Events:Dispatch('RMCommander:PlantC4', s_Bot.id, s_Job.Cache)
		end
	elseif p_Now - s_Job.WalkAt >= WALK_EVERY then
		s_Job.WalkAt = p_Now
		m_Bots:Walk(p_State, s_Bot, s_Cache, { near = 1.5 })
	end
	return s_Bot
end

---RealityMod's answer.
function Demolition:OnResult(p_State, p_PlayerId, p_Ok, p_Now)
	local s_Job = p_State.Demolition
	if s_Job ~= nil and s_Job.Bot == p_PlayerId and p_Ok then s_Job.PlantedAt = p_Now end
end

return Demolition()
