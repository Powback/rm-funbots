---@class Insurgency
---@overload fun():Insurgency
Insurgency = class('Insurgency')

-- What the AI commander wants in a RealityMod Insurgency round (RMCommander:RMState with `caches`). Team 1 looks for the
-- weapon caches and destroys them, team 2 guards them.
--
-- The attackers play with what players know:
--   found    somebody of the team came within SPOT_RANGE of a cache: squads assault it, the others close in behind them
--   marked   RealityMod gave the team the rough position (its marker is up to 80 m off on both axes): the possible places
--            around the marker are searched
--   nothing  every squad searches the next possible place (`cacheSites`, the same on every round of the map)
-- The defenders know every cache: most squads guard it, the others stand on the way the attackers come.
--
-- Only ids and numbers are kept here, never a player.

local m_Bots = require('SquadAI/Bots')

local ATTACKERS, DEFENDERS = 1, 2
local SPOT_RANGE = 20.0      -- metres: a cache this near is seen
local SPOT_HEIGHT = 6.0      -- ... on the same floor or the next one
local MARKER_RANGE = 120.0   -- metres from RealityMod's marker to the places the cache can be in
local SEARCH_MAX = 420.0     -- seconds for one place, the walk included: then another one (no way there, no survivors)
local ASSAULT_SHARE = 0.6    -- share of the squads that go to a found cache itself
local GUARD_SHARE = 0.6      -- share of the squads that guard the cache itself
local OUTPOST = 60.0         -- metres from the cache to the other squads
local OUTPOST_SIDE = 30.0    -- metres between two of them

local function _Num(p_Value)
	local s_Number = tonumber(p_Value)
	return s_Number ~= nil and s_Number == s_Number and math.abs(s_Number) ~= math.huge and s_Number or nil
end

---A point another mod sent, or nil when it is none.
local function _Point(p_Row)
	if type(p_Row) ~= 'table' then return nil end
	local s_X, s_Y, s_Z = _Num(p_Row.x), _Num(p_Row.y), _Num(p_Row.z)
	return s_X ~= nil and s_Y ~= nil and s_Z ~= nil and { x = s_X, y = s_Y, z = s_Z } or nil
end

local function _Near(p_A, p_B, p_Range)
	return m_Bots:Flat(p_A, p_B) <= p_Range and math.abs(p_A.y - p_B.y) <= SPOT_HEIGHT
end

---A point beside the line from the cache to where the enemy (or the own side) comes from.
local function _Outpost(p_Cache, p_From, p_Index)
	if p_From == nil then return p_Cache end
	local s_Dx, s_Dz = p_From.x - p_Cache.x, p_From.z - p_Cache.z
	local s_Length = math.sqrt(s_Dx * s_Dx + s_Dz * s_Dz)
	if s_Length < OUTPOST then return p_Cache end
	s_Dx, s_Dz = s_Dx / s_Length, s_Dz / s_Length
	-- 0, +1, -1, +2, -2, ... steps to the side
	local s_Side = math.ceil((p_Index - 1) / 2) * (p_Index % 2 == 0 and 1 or -1) * OUTPOST_SIDE
	return { x = p_Cache.x + s_Dx * OUTPOST - s_Dz * s_Side, y = p_Cache.y, z = p_Cache.z + s_Dz * OUTPOST + s_Dx * s_Side }
end

function Insurgency:__init()
	self:Reset()
	Events:Subscribe('Level:Destroy', self, self.Reset)
end

function Insurgency:Reset()
	self.m_Caches = {}     -- cache id -> { id, x, y, z, marker }
	self.m_Sites = {}      -- { x, y, z }
	self.m_Found = {}      -- cache id -> true: the attackers have seen it
	self.m_Searched = {}   -- site index -> true: no cache there
	self.m_Used = {}       -- site index -> true: a cache stood there, no other one comes
	self.m_Assault = {}    -- squad -> true: goes to the found cache itself
	self.m_Search = {}     -- squad -> { Site, Since }
	self.m_Round = nil
end

---Is it an Insurgency round?
function Insurgency:IsActive(p_State)
	return type(p_State) == 'table' and type(p_State.caches) == 'table'
end

---RealityMod's state, once a second.
function Insurgency:OnState(p_State)
	if not self:IsActive(p_State) then return end
	local s_Round = p_State.round and tostring(p_State.round.state) or ''
	-- a new round on the same map: other caches, under the same ids
	if s_Round ~= self.m_Round and s_Round == 'InGame' then self:Reset() end
	self.m_Round = s_Round

	self.m_Sites = {}
	for _, l_Row in ipairs(p_State.cacheSites or {}) do self.m_Sites[#self.m_Sites + 1] = _Point(l_Row) end

	local s_Caches = {}
	for _, l_Row in ipairs(p_State.caches) do
		local s_Cache = _Point(l_Row)
		if s_Cache ~= nil then
			s_Cache.id = m_Bots:Int(l_Row.id)
			local s_X, s_Z = _Num(l_Row.markerX), _Num(l_Row.markerZ)
			if l_Row.visible and s_X ~= nil and s_Z ~= nil then s_Cache.marker = { x = s_X, y = s_Cache.y, z = s_Z } end
			s_Caches[s_Cache.id] = s_Cache
		end
	end
	for l_Id, l_Old in pairs(self.m_Caches) do
		if s_Caches[l_Id] == nil then
			-- destroyed. The next one can stand where they have looked already, but not here
			self.m_Found[l_Id] = nil
			self.m_Searched = {}
			for l_Site, l_Point in ipairs(self.m_Sites) do
				if m_Bots:Flat(l_Point, l_Old) < 1.0 then self.m_Used[l_Site] = true end
			end
		end
	end
	self.m_Caches = s_Caches
	if s_Round == 'InGame' then self:_Look() end
end

---What the attackers see from where they are: the caches, and the places without one.
function Insurgency:_Look()
	for _, l_Player in pairs(PlayerManager:GetPlayersByTeam(ATTACKERS)) do
		local s_Pos = m_Bots:Alive(l_Player) and m_Bots:Pos(l_Player) or nil
		if s_Pos ~= nil then
			for l_Id, l_Cache in pairs(self.m_Caches) do
				if not self.m_Found[l_Id] and _Near(s_Pos, l_Cache, SPOT_RANGE) then
					self.m_Found[l_Id] = true
					print(string.format('[Insurgency] cache %d found by %s', l_Id, tostring(l_Player.name)))
				end
			end
			for l_Site, l_Point in ipairs(self.m_Sites) do
				if not self.m_Searched[l_Site] and _Near(s_Pos, l_Point, SPOT_RANGE * 0.5) then self.m_Searched[l_Site] = true end
			end
		end
	end
end

---The cache the team works on: { id, x, y, z }, for the attackers only when they have found it. By id: always the same.
---@param p_Team integer
---@return table|nil
function Insurgency:Cache(p_Team)
	local s_Best = nil
	for l_Id, l_Cache in pairs(self.m_Caches) do
		if (p_Team == DEFENDERS or self.m_Found[l_Id]) and (s_Best == nil or l_Id < s_Best.id) then s_Best = l_Cache end
	end
	return s_Best
end

---The places left to search, near RealityMod's marker when there is one.
function Insurgency:_Places()
	local function left(p_Marker)
		local s_List = {}
		for l_Site, l_Point in ipairs(self.m_Sites) do
			if not self.m_Used[l_Site] and not self.m_Searched[l_Site]
				and (p_Marker == nil or m_Bots:Flat(l_Point, p_Marker) <= MARKER_RANGE) then s_List[#s_List + 1] = l_Site end
		end
		return s_List
	end
	for _, l_Cache in pairs(self.m_Caches) do
		if l_Cache.marker ~= nil and not self.m_Found[l_Cache.id] then
			local s_List = left(l_Cache.marker)
			-- all of them given up: once more, it is one of these
			if #s_List == 0 then
				for l_Site, l_Point in ipairs(self.m_Sites) do
					if m_Bots:Flat(l_Point, l_Cache.marker) <= MARKER_RANGE then self.m_Searched[l_Site] = nil end
				end
				s_List = left(l_Cache.marker)
			end
			if #s_List > 0 then return s_List end
		end
	end
	local s_List = left(nil)
	if #s_List == 0 then
		self.m_Searched = {}
		s_List = left(nil)
	end
	return s_List
end

---The place a squad searches: the nearest one, one with fewer squads on it first. It keeps it until it has been there.
function Insurgency:_SearchPlace(p_Squad, p_Here, p_Squads, p_Now)
	local s_Search = self.m_Search[p_Squad]
	if s_Search ~= nil and p_Now - s_Search.Since > SEARCH_MAX then
		self.m_Searched[s_Search.Site] = true
	end
	local s_Places = self:_Places()
	if s_Search ~= nil then
		for _, l_Site in ipairs(s_Places) do
			if l_Site == s_Search.Site and p_Now - s_Search.Since <= SEARCH_MAX then return l_Site end
		end
	end
	local s_Taken = {}
	for _, l_Squad in ipairs(p_Squads) do
		local s_Other = self.m_Search[l_Squad]
		if l_Squad ~= p_Squad and s_Other ~= nil then s_Taken[s_Other.Site] = (s_Taken[s_Other.Site] or 0) + 1 end
	end
	local s_Best, s_BestTaken, s_BestDistance = nil, math.huge, math.huge
	for _, l_Site in ipairs(s_Places) do
		local s_Count, s_Distance = s_Taken[l_Site] or 0, p_Here ~= nil and m_Bots:Flat(self.m_Sites[l_Site], p_Here) or 0.0
		if s_Count < s_BestTaken or (s_Count == s_BestTaken and s_Distance < s_BestDistance) then
			s_Best, s_BestTaken, s_BestDistance = l_Site, s_Count, s_Distance
		end
	end
	self.m_Search[p_Squad] = s_Best ~= nil and { Site = s_Best, Since = p_Now } or nil
	return s_Best
end

local function _Objective(p_Kind, p_Point, p_Ref, p_Cache, p_Threat)
	return { kind = p_Kind, x = p_Point.x, y = p_Point.y, z = p_Point.z, ref = p_Ref, cache = p_Cache, threat = p_Threat }
end

---What every squad does: squad -> { kind, x, y, z, ref, cache = id of the cache to destroy, threat }. A squad without an
---entry has nothing to do in the mode (no caches on the map).
---@param p_Squads integer[]
---@param p_Here fun(p_Squad: integer): table|nil where the squad is
---@param p_HasC4 fun(p_Squad: integer): boolean
---@param p_Base table|nil the own main base
---@param p_EnemyBase table|nil
function Insurgency:Plan(p_Team, p_Squads, p_Here, p_HasC4, p_Base, p_EnemyBase, p_Now)
	local s_Plan = {}
	local s_Cache = self:Cache(p_Team)
	if p_Team == DEFENDERS then
		if s_Cache == nil then return s_Plan end
		local s_Guards = math.max(1, math.floor(#p_Squads * GUARD_SHARE + 0.5))
		for l_Index, l_Squad in ipairs(p_Squads) do
			local s_Point = l_Index <= s_Guards and s_Cache or _Outpost(s_Cache, p_EnemyBase, l_Index - s_Guards)
			s_Plan[l_Squad] = _Objective('defend', s_Point, 'cache ' .. s_Cache.id, nil, p_EnemyBase)
		end
		return s_Plan
	end
	if s_Cache ~= nil then
		self.m_Search = {}
		-- the squads with C4 first (without C4 a cache stays where it is), then the ones on their way there, then the nearest
		local s_Order, s_C4, s_Distance = {}, {}, {}
		for l_Index, l_Squad in ipairs(p_Squads) do
			local s_Here = p_Here(l_Squad)
			s_Order[l_Index], s_C4[l_Squad], s_Distance[l_Squad] = l_Squad, p_HasC4(l_Squad), s_Here ~= nil and m_Bots:Flat(s_Here, s_Cache) or math.huge
		end
		table.sort(s_Order, function(p_A, p_B)
			if s_C4[p_A] ~= s_C4[p_B] then return s_C4[p_A] end
			if self.m_Assault[p_A] ~= self.m_Assault[p_B] then return self.m_Assault[p_A] == true end
			if s_Distance[p_A] ~= s_Distance[p_B] then return s_Distance[p_A] < s_Distance[p_B] end
			return p_A < p_B
		end)
		local s_Assault = math.max(1, math.ceil(#s_Order * ASSAULT_SHARE))
		self.m_Assault = {}
		for l_Index, l_Squad in ipairs(s_Order) do
			self.m_Assault[l_Squad] = l_Index <= s_Assault or nil
			local s_Point = l_Index <= s_Assault and s_Cache or _Outpost(s_Cache, p_Base, l_Index - s_Assault)
			s_Plan[l_Squad] = _Objective('attack', s_Point, 'cache ' .. s_Cache.id, l_Index <= s_Assault and s_Cache.id or nil)
		end
		return s_Plan
	end
	self.m_Assault = {}
	if next(self.m_Caches) == nil then return s_Plan end
	for _, l_Squad in ipairs(p_Squads) do
		local s_Site = self:_SearchPlace(l_Squad, p_Here(l_Squad) or p_Base, p_Squads, p_Now)
		if s_Site ~= nil then s_Plan[l_Squad] = _Objective('attack', self.m_Sites[s_Site], 'search ' .. s_Site) end
	end
	return s_Plan
end

if g_Insurgency == nil then
	---@type Insurgency
	g_Insurgency = Insurgency()
end

return g_Insurgency
