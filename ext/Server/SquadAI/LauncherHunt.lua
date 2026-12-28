-- LauncherHunt: a squad's launcher bot goes after enemy armour its team has seen. Ported from
-- SquadAI/legacy/SquadLeaderAI.lua onto the engine's vehicles and raycasts and fun-bots' FunBots:Command.
--
-- Armour stands off from the objective and the launcher bot stays with its squad, so on their own they never come within
-- a launcher's range of each other. A team KNOWS an enemy armoured vehicle when one of its bots within SEEN_RANGE has a
-- clear line to it (a few rays every REFRESH s), for MEMORY s. The launcher bot of a squad within HUNT_RANGE of it goes
-- to a spot SPOT_MIN..SPOT_MAX from it with a clear line, nearest to the bot, and fires. It is out of the squad's
-- formation and contact drill meanwhile.

local LOG = '[SquadLeaderAI] '
local m_Bots = require('SquadAI/Bots')

local SEEN_RANGE = 400.0
local MEMORY = 30.0             -- seconds
local REFRESH = 2.0             -- seconds between two looks of a team
local RAYS = 8                  -- per look
local HUNT_RANGE = 450.0
local SPOT_MIN, SPOT_MAX = 70.0, 130.0
local FIRE_MIN = 20.0           -- metres: nearer, the rocket is no use to the one who fires it
local HUNT_TIME = 120.0         -- seconds
local CHECK_EVERY = 5.0         -- seconds between two looks for a target
local FIRE_EVERY = 5.0          -- seconds between orders to fire, each FIRE_TIME long
local FIRE_TIME = 6.0
local SPOT_EVERY = 15.0         -- seconds at a spot without a line to it: another one
local REST = 20.0               -- seconds after a hunt
local EYE, HULL = 1.6, 1.5      -- metres above the ground: a standing soldier's eye, a vehicle's hull
local FLOOR = 8.0               -- metres the ground of a spot may be above or below the bot

-- parts of the blueprint names of armoured vehicles
local ARMOUR = { 't90', 't72', 'm1a', 'm1abrams', 'abrams', 'lav', 'btr', 'bmp', 'm1128', 'sprut', '2s25', 'tunguska', 'linebacker', 'aav' }

local LauncherHunt = class('LauncherHunt')

function LauncherHunt:__init()
	self:_Clear()
	Events:Subscribe('Level:Destroy', self, self._Clear)
end

function LauncherHunt:_Clear()
	self.m_Known = { {}, {} }     -- team -> vehicle instanceId -> { Entity, Name, Pos, SeenAt }
	self.m_LookedAt = {}
end

local function _Log(p_State, p_Text)
	print(LOG .. string.format('squad %d/%d: %s', p_State.Team, p_State.Squad, p_Text))
end

---@param p_Type string|nil VehicleEntityData.controllableType
function LauncherHunt:IsArmour(p_Type)
	local s_Name = type(p_Type) == 'string' and p_Type:lower():match('[^/]+$') or ''
	for _, l_Part in ipairs(ARMOUR) do
		if s_Name:find(l_Part, 1, true) then return s_Name end
	end
	return nil
end

local function _Up(p_Position, p_Height)
	return Vec3(p_Position.x, p_Position.y + p_Height, p_Position.z)
end

local function _Ray(p_From, p_To)
	local s_Hits = RaycastManager:CollisionRaycast(p_From, p_To, 1, 0,
		RayCastFlags.DontCheckWater | RayCastFlags.DontCheckCharacter | RayCastFlags.DontCheckRagdoll)
	return s_Hits ~= nil and s_Hits[1] ~= nil and s_Hits[1].position or nil
end

---Nothing between a soldier at p_From and the vehicle at p_Vehicle (the ray may end on the vehicle itself).
local function _ClearLine(p_From, p_Vehicle)
	local s_To = _Up(p_Vehicle, HULL)
	local s_Hit = _Ray(_Up(p_From, EYE), s_To)
	return s_Hit == nil or s_Hit:Distance(s_To) < 4.5
end

---What the team knows of enemy armour, looked up again every REFRESH s.
function LauncherHunt:_Look(p_Team, p_Now)
	local s_Known = self.m_Known[p_Team]
	if p_Now - (self.m_LookedAt[p_Team] or -1000.0) < REFRESH then return s_Known end
	self.m_LookedAt[p_Team] = p_Now
	local s_Friends = nil
	local s_Rays = 0
	local s_Iterator = EntityManager:GetIterator('ServerVehicleEntity')
	local s_Entity = s_Iterator:Next()
	while s_Entity ~= nil and s_Rays < RAYS do
		pcall(function() -- an entity on its way out has no transform any more
			local s_Vehicle = ControllableEntity(s_Entity)
			local s_Driver = s_Vehicle:GetPlayerInEntry(0)
			local s_Name = s_Driver ~= nil and s_Driver.teamId ~= p_Team and self:IsArmour(VehicleEntityData(s_Vehicle.data).controllableType)
			if not s_Name then return end
			local s_Pos = s_Vehicle.transform.trans:Clone()
			if s_Friends == nil then
				s_Friends = {}
				for _, l_Player in pairs(PlayerManager:GetPlayersByTeam(p_Team)) do
					if m_Bots:Alive(l_Player) then s_Friends[#s_Friends + 1] = m_Bots:Pos(l_Player):Clone() end
				end
			end
			-- the nearest first, until one sees it
			table.sort(s_Friends, function(p_A, p_B) return p_A:Distance(s_Pos) < p_B:Distance(s_Pos) end)
			for _, l_Here in ipairs(s_Friends) do
				if s_Rays >= RAYS or l_Here:Distance(s_Pos) > SEEN_RANGE then break end
				s_Rays = s_Rays + 1
				if _ClearLine(l_Here, s_Pos) then
					s_Known[s_Vehicle.instanceId] = { Entity = s_Vehicle, Name = s_Name, Pos = s_Pos, SeenAt = p_Now }
					break
				end
			end
		end)
		s_Entity = s_Iterator:Next()
	end
	for l_Id, l_Vehicle in pairs(s_Known) do
		local s_Crewed = pcall(function() assert(l_Vehicle.Entity.transform ~= nil and l_Vehicle.Entity:GetPlayerInEntry(0) ~= nil) end)
		if not s_Crewed or p_Now - l_Vehicle.SeenAt > MEMORY then s_Known[l_Id] = nil end
	end
	return s_Known
end

---A spot to fire from: a clear line to the vehicle, nearest to the bot. fun-bots routes to the walkable ground there.
local function _Spot(p_Here, p_Vehicle, p_Try)
	local s_Dx, s_Dz = p_Here.x - p_Vehicle.x, p_Here.z - p_Vehicle.z
	local s_Angle = math.atan(s_Dz, s_Dx)
	local s_Range = math.max(SPOT_MIN + 10.0, math.min(SPOT_MAX - 10.0, math.sqrt(s_Dx * s_Dx + s_Dz * s_Dz)))
	for l_Step = p_Try, p_Try + 11 do
		-- ahead, then to both sides in steps of 15 degrees; every third nearer
		local s_Turn = math.ceil(l_Step / 2) * math.rad(15) * (l_Step % 2 == 0 and 1 or -1)
		local s_R = l_Step % 3 == 2 and SPOT_MIN + 10.0 or s_Range
		local s_X, s_Z = p_Vehicle.x + math.cos(s_Angle + s_Turn) * s_R, p_Vehicle.z + math.sin(s_Angle + s_Turn) * s_R
		local s_Ground = _Ray(Vec3(s_X, p_Here.y + FLOOR, s_Z), Vec3(s_X, p_Here.y - FLOOR, s_Z))
		if s_Ground ~= nil and _ClearLine(s_Ground, p_Vehicle) then return s_Ground, l_Step + 1 end
	end
	return nil, 0
end

---The bot hunting for the squad, or nil: it has its orders, the rest of the squad goes on without it.
---@param p_Alive Player[]
---@param p_Busy fun(p_Bot: Player): boolean
---@param p_Kit fun(p_Bot: Player): string
---@return Player|nil
function LauncherHunt:Update(p_State, p_Alive, p_Busy, p_Kit, p_Now)
	local s_Known = self:_Look(p_State.Team, p_Now)
	local s_Hunt = p_State.Hunt
	if s_Hunt == nil then
		if next(s_Known) == nil or p_Now - (p_State.HuntChecked or -1000.0) < CHECK_EVERY then return nil end
		p_State.HuntChecked = p_Now
		for _, l_Bot in ipairs(p_Alive) do
			if p_Kit(l_Bot):find('AntiTank', 1, true) and not p_Busy(l_Bot) and m_Bots:Seat(l_Bot) == nil then
				local s_Here = m_Bots:Pos(l_Bot)
				local s_Id, s_Best = nil, HUNT_RANGE
				for l_Id, l_Vehicle in pairs(s_Known) do
					local s_D = s_Here:Distance(l_Vehicle.Pos)
					if s_D < s_Best then s_Id, s_Best = l_Id, s_D end
				end
				if s_Id ~= nil then
					p_State.Hunt = { BotId = l_Bot.id, Id = s_Id, Since = p_Now, Try = 0, SpotAt = -1000.0, FiredAt = -1000.0, Fired = 0 }
					_Log(p_State, string.format('%s goes after a %s %d m away', l_Bot.name, s_Known[s_Id].Name, math.floor(s_Best)))
					Events:Dispatch('RMCommander:SquadReport', p_State.Team, p_State.Squad, 'at-hunt', 'after a ' .. s_Known[s_Id].Name, s_Here.x, s_Here.y, s_Here.z)
					break
				end
			end
		end
		s_Hunt = p_State.Hunt
		if s_Hunt == nil then return nil end
	end
	local s_Bot = nil
	for _, l_Bot in ipairs(p_Alive) do if l_Bot.id == s_Hunt.BotId then s_Bot = l_Bot end end
	local s_Target = s_Known[s_Hunt.Id]
	local s_Vehicle, s_Driver = nil, nil
	if s_Target ~= nil then -- known from the last look: it can be a wreck since
		pcall(function() s_Vehicle, s_Driver = s_Target.Entity.transform.trans, s_Target.Entity:GetPlayerInEntry(0) end)
		if s_Vehicle == nil or s_Driver == nil then s_Target = nil end
	end
	local s_End = s_Bot == nil and 'the hunter died' or (s_Target == nil and 'it is gone or out of sight')
		or (p_Now - s_Hunt.Since > HUNT_TIME and 'out of time') or nil
	if s_End ~= nil then
		_Log(p_State, string.format('launcher hunt ends after %d s, %d times told to fire%s: %s', math.floor(p_Now - s_Hunt.Since), s_Hunt.Fired,
			s_Hunt.Refused ~= nil and string.format(', %d times it could not (%s)', s_Hunt.Refused, tostring(s_Hunt.Why)) or '', s_End))
		p_State.Hunt, p_State.HuntChecked = nil, p_Now + REST
		p_State.Placed[s_Hunt.BotId] = nil -- its place in the squad again
		return nil
	end
	local s_Here = m_Bots:Pos(s_Bot)
	local s_Distance = s_Here:Distance(s_Vehicle)
	if s_Distance >= FIRE_MIN and s_Distance <= SPOT_MAX and p_Now - s_Hunt.FiredAt >= FIRE_EVERY and _ClearLine(s_Here, s_Vehicle) then
		s_Hunt.FiredAt, s_Hunt.Fired, s_Hunt.SpotAt = p_Now, s_Hunt.Fired + 1, p_Now
		m_Bots:Hold(p_State, s_Bot)
		local s_Status, s_Note = m_Bots:Status(m_Bots:Fire(p_State, s_Bot, s_Driver.id, FIRE_TIME))
		if s_Status == 'failed' then s_Hunt.Refused, s_Hunt.Why = (s_Hunt.Refused or 0) + 1, s_Note end
		return s_Bot
	end
	local s_Cmd = p_State.Cmd[s_Bot.id]
	local s_Walking = s_Cmd ~= nil and s_Cmd.Id == s_Hunt.Walk and m_Bots:Status(s_Hunt.Walk) ~= 'done' and m_Bots:Status(s_Hunt.Walk) ~= 'failed'
	if not s_Walking and (s_Hunt.Walk == nil or p_Now - s_Hunt.SpotAt > SPOT_EVERY) and p_Now - (s_Hunt.LookedAt or -1000.0) >= CHECK_EVERY then
		s_Hunt.LookedAt = p_Now
		local s_Spot
		s_Spot, s_Hunt.Try = _Spot(s_Here, s_Vehicle, s_Hunt.Try)
		if s_Spot ~= nil then
			s_Hunt.Walk, s_Hunt.SpotAt = m_Bots:Walk(p_State, s_Bot, s_Spot), p_Now
		end
	end
	return s_Bot
end

return LauncherHunt()
