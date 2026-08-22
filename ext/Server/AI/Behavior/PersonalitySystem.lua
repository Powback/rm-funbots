---@class PersonalitySystem
---@overload fun():PersonalitySystem
PersonalitySystem = class('PersonalitySystem')

---@type Logger
local m_Logger = Logger("PersonalitySystem", true)

-- Personality traits
local PersonalityTrait = {
	-- Aggression: How likely to engage vs avoid combat
	Aggression = "aggression",

	-- Caution: How careful vs reckless
	Caution = "caution",

	-- Teamwork: How well works with squad vs solo
	Teamwork = "teamwork",

	-- Initiative: How likely to act without orders
	Initiative = "initiative",

	-- Discipline: How well follows orders
	Discipline = "discipline",

	-- Accuracy: Shooting skill modifier
	Accuracy = "accuracy",

	-- Reaction: How fast to react to threats
	Reaction = "reaction",

	-- Morale: How resistant to suppression/fear
	Morale = "morale",
}

-- Personality archetypes
local PersonalityArchetype = {
	Veteran = "veteran",         -- Experienced, balanced
	Aggressive = "aggressive",   -- Rush-heavy, low caution
	Defensive = "defensive",     -- High caution, hold positions
	Sniper = "sniper",           -- High accuracy, low aggression
	Support = "support",         -- High teamwork, suppressive
	Leader = "leader",           -- High initiative, discipline
	Rookie = "rookie",           -- Low stats, high morale
	Elite = "elite",             -- High everything
}

-- Archetype trait templates
local ARCHETYPE_TRAITS = {
	[PersonalityArchetype.Veteran] = {
		aggression = 0.6,
		caution = 0.6,
		teamwork = 0.7,
		initiative = 0.5,
		discipline = 0.7,
		accuracy = 0.7,
		reaction = 0.6,
		morale = 0.8,
	},
	[PersonalityArchetype.Aggressive] = {
		aggression = 0.9,
		caution = 0.3,
		teamwork = 0.5,
		initiative = 0.8,
		discipline = 0.4,
		accuracy = 0.6,
		reaction = 0.7,
		morale = 0.6,
	},
	[PersonalityArchetype.Defensive] = {
		aggression = 0.3,
		caution = 0.9,
		teamwork = 0.7,
		initiative = 0.3,
		discipline = 0.8,
		accuracy = 0.6,
		reaction = 0.5,
		morale = 0.7,
	},
	[PersonalityArchetype.Sniper] = {
		aggression = 0.2,
		caution = 0.8,
		teamwork = 0.4,
		initiative = 0.4,
		discipline = 0.7,
		accuracy = 0.95,
		reaction = 0.5,
		morale = 0.6,
	},
	[PersonalityArchetype.Support] = {
		aggression = 0.5,
		caution = 0.6,
		teamwork = 0.9,
		initiative = 0.4,
		discipline = 0.7,
		accuracy = 0.5,
		reaction = 0.5,
		morale = 0.7,
	},
	[PersonalityArchetype.Leader] = {
		aggression = 0.6,
		caution = 0.5,
		teamwork = 0.9,
		initiative = 0.9,
		discipline = 0.9,
		accuracy = 0.7,
		reaction = 0.7,
		morale = 0.9,
	},
	[PersonalityArchetype.Rookie] = {
		aggression = 0.4,
		caution = 0.4,
		teamwork = 0.5,
		initiative = 0.3,
		discipline = 0.5,
		accuracy = 0.4,
		reaction = 0.4,
		morale = 0.5,
	},
	[PersonalityArchetype.Elite] = {
		aggression = 0.8,
		caution = 0.7,
		teamwork = 0.9,
		initiative = 0.8,
		discipline = 0.9,
		accuracy = 0.9,
		reaction = 0.9,
		morale = 0.95,
	},
}

function PersonalitySystem:__init()
	self:RegisterVars()
	self:RegisterEvents()
	m_Logger:Write("PersonalitySystem initialized")
end

function PersonalitySystem:RegisterVars()
	-- Bot personalities
	---@type table<string, Personality>
	self.m_Personalities = {}
end

---@class Personality
---@field botName string
---@field archetype string
---@field traits table<string, number>
---@field currentMorale number Dynamic morale
---@field kills integer
---@field deaths integer
---@field combatTime number
---@field idleChatter boolean

function PersonalitySystem:RegisterEvents()
	Events:Subscribe('Player:Killed', self, self.OnPlayerKilled)
	Events:Subscribe('Engine:Update', self, self.OnUpdate)
end

-- =============================================
-- Personality Assignment
-- =============================================

---Assign personality to bot
---@param p_Bot Bot
---@param p_Archetype string|nil
---@return Personality
function PersonalitySystem:AssignPersonality(p_Bot, p_Archetype)
	if not p_Bot or not p_Bot.m_Player then
		return nil
	end

	local s_BotName = p_Bot.m_Player.name

	-- If already has personality, return it
	if self.m_Personalities[s_BotName] then
		return self.m_Personalities[s_BotName]
	end

	-- Select archetype
	local s_Archetype = p_Archetype or self:SelectArchetypeForBot(p_Bot)

	-- Create personality
	local s_Personality = {
		botName = s_BotName,
		archetype = s_Archetype,
		traits = self:GenerateTraits(s_Archetype),
		currentMorale = 1.0,
		kills = 0,
		deaths = 0,
		combatTime = 0,
		idleChatter = math.random() > 0.5,
	}

	self.m_Personalities[s_BotName] = s_Personality
	p_Bot.m_Personality = s_Personality

	m_Logger:Write("Assigned personality " .. s_Archetype .. " to " .. s_BotName)
	return s_Personality
end

---Select archetype based on bot kit/role
---@param p_Bot Bot
---@return string
function PersonalitySystem:SelectArchetypeForBot(p_Bot)
	local s_Kit = p_Bot.m_Kit or "assault"

	-- Kit-based selection
	local s_KitArchetypes = {
		assault = { "veteran", "aggressive", "elite" },
		engineer = { "support", "defensive", "veteran" },
		support = { "support", "defensive" },
		recon = { "sniper", "veteran" },
		medic = { "support", "defensive" },
		rifleman = { "veteran", "aggressive", "rookie" },
		machinegunner = { "support", "defensive" },
		marksman = { "sniper", "veteran" },
		grenadier = { "aggressive", "veteran" },
		squadleader = { "leader", "veteran", "elite" },
	}

	local s_Options = s_KitArchetypes[s_Kit] or { "veteran", "rookie" }
	return s_Options[math.random(1, #s_Options)]
end

---Generate traits with variation
---@param p_Archetype string
---@return table<string, number>
function PersonalitySystem:GenerateTraits(p_Archetype)
	local s_Template = ARCHETYPE_TRAITS[p_Archetype] or ARCHETYPE_TRAITS[PersonalityArchetype.Veteran]
	local s_Traits = {}

	-- Apply variation (±10%)
	for l_Trait, l_Value in pairs(s_Template) do
		local s_Variation = (math.random() - 0.5) * 0.2 -- ±10%
		s_Traits[l_Trait] = math.max(0, math.min(1, l_Value + s_Variation))
	end

	return s_Traits
end

-- =============================================
-- Trait Access
-- =============================================

---Get personality for bot
---@param p_Bot Bot
---@return Personality|nil
function PersonalitySystem:GetPersonality(p_Bot)
	if not p_Bot or not p_Bot.m_Player then
		return nil
	end
	return self.m_Personalities[p_Bot.m_Player.name]
end

---Get trait value
---@param p_Bot Bot
---@param p_Trait string
---@return number
function PersonalitySystem:GetTrait(p_Bot, p_Trait)
	local s_Personality = self:GetPersonality(p_Bot)
	if not s_Personality then
		return 0.5 -- Default
	end
	return s_Personality.traits[p_Trait] or 0.5
end

---Get effective morale (base + dynamic)
---@param p_Bot Bot
---@return number
function PersonalitySystem:GetMorale(p_Bot)
	local s_Personality = self:GetPersonality(p_Bot)
	if not s_Personality then
		return 0.5
	end
	return s_Personality.traits.morale * s_Personality.currentMorale
end

-- =============================================
-- Behavior Modifiers
-- =============================================

---Should bot engage target?
---@param p_Bot Bot
---@param p_Distance number
---@return boolean
function PersonalitySystem:ShouldEngage(p_Bot, p_Distance)
	local s_Aggression = self:GetTrait(p_Bot, "aggression")
	local s_Caution = self:GetTrait(p_Bot, "caution")
	local s_Morale = self:GetMorale(p_Bot)

	-- Higher aggression = more likely to engage
	-- Higher caution = less likely at range
	-- Lower morale = less likely to engage

	local s_BaseChance = s_Aggression * s_Morale
	local s_DistancePenalty = (p_Distance / 100) * s_Caution

	return math.random() < (s_BaseChance - s_DistancePenalty)
end

---Should bot take cover?
---@param p_Bot Bot
---@param p_ThreatLevel number 0-1
---@return boolean
function PersonalitySystem:ShouldTakeCover(p_Bot, p_ThreatLevel)
	local s_Caution = self:GetTrait(p_Bot, "caution")
	local s_Morale = self:GetMorale(p_Bot)

	-- Higher caution = more likely to take cover
	-- Lower morale = more likely to take cover

	local s_Chance = s_Caution + (1 - s_Morale) * 0.5 + p_ThreatLevel * 0.3
	return math.random() < s_Chance
end

---Get accuracy modifier
---@param p_Bot Bot
---@param p_IsMoving boolean
---@param p_IsSuppressed boolean
---@return number
function PersonalitySystem:GetAccuracyModifier(p_Bot, p_IsMoving, p_IsSuppressed)
	local s_BaseAccuracy = self:GetTrait(p_Bot, "accuracy")
	local s_Morale = self:GetMorale(p_Bot)

	local s_Modifier = s_BaseAccuracy

	if p_IsMoving then
		s_Modifier = s_Modifier * 0.6
	end

	if p_IsSuppressed then
		s_Modifier = s_Modifier * (0.5 + s_Morale * 0.3)
	end

	return math.max(0.1, s_Modifier)
end

---Get reaction time modifier
---@param p_Bot Bot
---@return number
function PersonalitySystem:GetReactionModifier(p_Bot)
	local s_Reaction = self:GetTrait(p_Bot, "reaction")
	-- Lower value = faster reaction
	return 1.5 - s_Reaction -- 0.5 to 1.5 multiplier
end

---Should bot follow orders or act independently?
---@param p_Bot Bot
---@return boolean
function PersonalitySystem:ShouldFollowOrders(p_Bot)
	local s_Discipline = self:GetTrait(p_Bot, "discipline")
	local s_Initiative = self:GetTrait(p_Bot, "initiative")

	-- Higher discipline = follow orders
	-- Higher initiative = might act independently
	return math.random() < (s_Discipline - s_Initiative * 0.3)
end

---Should bot help teammate?
---@param p_Bot Bot
---@param p_TeammateDistance number
---@return boolean
function PersonalitySystem:ShouldHelpTeammate(p_Bot, p_TeammateDistance)
	local s_Teamwork = self:GetTrait(p_Bot, "teamwork")
	local s_Morale = self:GetMorale(p_Bot)

	local s_Chance = s_Teamwork * s_Morale * (1 - p_TeammateDistance / 100)
	return math.random() < s_Chance
end

-- =============================================
-- Dynamic Morale
-- =============================================

---Update morale based on events
---@param p_Bot Bot
---@param p_Event string
---@param p_Value number|nil
function PersonalitySystem:UpdateMorale(p_Bot, p_Event, p_Value)
	local s_Personality = self:GetPersonality(p_Bot)
	if not s_Personality then
		return
	end

	local s_MoraleChange = 0

	if p_Event == "kill" then
		s_MoraleChange = 0.1
		s_Personality.kills = s_Personality.kills + 1

	elseif p_Event == "death" then
		s_MoraleChange = -0.15
		s_Personality.deaths = s_Personality.deaths + 1

	elseif p_Event == "teammate_death" then
		s_MoraleChange = -0.1

	elseif p_Event == "objective_captured" then
		s_MoraleChange = 0.15

	elseif p_Event == "objective_lost" then
		s_MoraleChange = -0.1

	elseif p_Event == "suppressed" then
		s_MoraleChange = -0.05

	elseif p_Event == "order_completed" then
		s_MoraleChange = 0.05

	elseif p_Event == "time_decay" then
		-- Slow recovery toward base morale
		local s_BaseMorale = s_Personality.traits.morale
		s_MoraleChange = (s_BaseMorale - s_Personality.currentMorale) * 0.01
	end

	s_Personality.currentMorale = math.max(0.1, math.min(1.0,
		s_Personality.currentMorale + s_MoraleChange))
end

-- =============================================
-- Events
-- =============================================

---Handle player killed
---@param p_Player Player
function PersonalitySystem:OnPlayerKilled(p_Player)
	if not p_Player then
		return
	end

	-- Update killer's morale
	local s_Attacker = p_Player.killedBy
	if s_Attacker then
		local s_AttackerBot = self:FindBotByPlayer(s_Attacker)
		if s_AttackerBot then
			self:UpdateMorale(s_AttackerBot, "kill")
		end
	end

	-- Update victim's squad morale
	local s_TeamId = p_Player.teamId
	local s_SquadId = p_Player.squadId

	if s_SquadId and s_SquadId > 0 then
		local s_SquadBots = self:GetBotsInSquad(s_TeamId, s_SquadId)
		for _, l_Bot in ipairs(s_SquadBots) do
			self:UpdateMorale(l_Bot, "teammate_death")
		end
	end
end

---Main update
---@param p_DeltaTime number
function PersonalitySystem:OnUpdate(p_DeltaTime)
	-- Periodic morale decay/recovery
	for l_Name, l_Personality in pairs(self.m_Personalities) do
		local s_Bot = self:FindBotByName(l_Name)
		if s_Bot then
			self:UpdateMorale(s_Bot, "time_decay")
		end
	end
end

-- =============================================
-- Utility
-- =============================================

---Find bot by player
---@param p_Player Player
---@return Bot|nil
function PersonalitySystem:FindBotByPlayer(p_Player)
	-- Would need to integrate with BotManager
	return nil
end

---Find bot by name
---@param p_Name string
---@return Bot|nil
function PersonalitySystem:FindBotByName(p_Name)
	-- Would need to integrate with BotManager
	return nil
end

---Get bots in squad
---@param p_TeamId integer
---@param p_SquadId integer
---@return Bot[]
function PersonalitySystem:GetBotsInSquad(p_TeamId, p_SquadId)
	-- Would need to integrate with utilities
	return {}
end

-- Expose types
PersonalitySystem.Trait = PersonalityTrait
PersonalitySystem.Archetype = PersonalityArchetype

-- Singleton
if g_PersonalitySystem == nil then
	---@type PersonalitySystem
	g_PersonalitySystem = PersonalitySystem()
end

return g_PersonalitySystem
