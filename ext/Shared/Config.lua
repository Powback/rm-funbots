---@class RMFunBotsConfig
---@overload fun():RMFunBotsConfig
RMFunBotsConfig = class('RMFunBotsConfig')

-- =============================================
-- RM-FunBots Configuration
-- =============================================
-- This file contains all configurable settings for the RM-FunBots integration.
-- Modify these values to tune bot behavior for your server.

local Config = {
	-- =============================================
	-- General Settings
	-- =============================================
	Debug = true,                          -- Enable debug logging
	Enabled = true,                        -- Master enable/disable switch

	-- =============================================
	-- Squad Settings
	-- =============================================
	Squad = {
		MaxBotsPerSquad = 7,               -- Max bots in a single squad (leave room for human SL)
		MaxSquadsWithBots = 4,             -- Max squads per team that can have bots
		PreferHumanSquads = true,          -- Bots prefer joining squads with humans
		FollowHumanSL = true,              -- Bots prioritize following human squad leaders
		AutoFillEmptySquads = false,       -- Create bot-only squads when no humans
		MinSquadSizeForSpecialists = 4,    -- Minimum squad size before assigning specialist kits
	},

	-- =============================================
	-- Spawn Settings
	-- =============================================
	Spawn = {
		PreferRallyPoints = true,          -- Bots prefer Rally Points over FOBs
		RallyPointWeight = 100,            -- Weight for Rally Point selection
		FobWeight = 50,                    -- Weight for FOB selection
		BaseSpawnWeight = 10,              -- Weight for base spawn selection
		RespawnDelay = 5.0,                -- Seconds to wait before respawning
		UseRMSpawnSystem = true,           -- Use RM spawn points (disable for vanilla spawning)
	},

	-- =============================================
	-- Kit Settings
	-- =============================================
	Kit = {
		UseRMKitLimits = true,             -- Enforce RM kit limitations
		PrioritizeMedics = true,           -- Ensure squads have medics
		PrioritizeAT = true,               -- Ensure squads have anti-tank capability

		-- Kit composition targets (percentage of squad)
		TargetComposition = {
			Medic = 0.25,                  -- 25% medics (2 per 8-man squad)
			AutomaticRifleman = 0.125,     -- 12.5% ARs (1 per squad)
			LightAntiTank = 0.125,         -- 12.5% LATs (1 per squad)
			Rifleman = 0.5,                -- 50% riflemen (fill the rest)
		},

		-- Kit priorities (higher = assigned first)
		Priorities = {
			SquadLeader = 100,
			Medic = 90,
			AutomaticRifleman = 80,
			LightAntiTank = 75,
			Rifleman = 50,
			CombatEngineer = 45,
			Grenadier = 40,
			Breacher = 35,
			MachineGunner = 30,
			HeavyAntiTank = 25,
			AntiAir = 20,
			Marksman = 15,
			Spotter = 10,
			Sniper = 5,
		},
	},

	-- =============================================
	-- Formation Settings
	-- =============================================
	Formation = {
		DefaultFormation = "column",       -- column, line, wedge, staggered, diamond
		Spacing = 5.0,                     -- Meters between bots in formation
		AttackSpread = 8.0,                -- Spread when attacking
		DefendRadius = 15.0,               -- Radius for defensive positions
		RegroupDistance = 30.0,            -- Distance before calling regroup
		ObjectiveTolerance = 10.0,         -- Distance to consider "at objective"
	},

	-- =============================================
	-- Combat Settings
	-- =============================================
	Combat = {
		EngageOnSight = true,              -- Bots engage enemies automatically
		HoldFireUntilOrdered = false,      -- Wait for SL to order engagement
		SuppressiveFireEnabled = true,     -- Enable suppressive fire behavior
		FlankingEnabled = true,            -- Enable flanking maneuvers
		BoundingOverwatchEnabled = false,  -- Enable bounding overwatch (Phase 4)
	},

	-- =============================================
	-- Command Response Settings
	-- =============================================
	Commands = {
		RespondToTacRose = true,           -- Respond to TacRose commands
		RespondToSLMarkers = true,         -- Respond to SL markers on map
		RespondToVoice = false,            -- Respond to voice commands (Phase 3)
		AcknowledgeCommands = true,        -- Bots acknowledge received commands

		-- Command timeouts (seconds)
		FollowMeTimeout = 30.0,            -- How long to follow before resuming normal behavior
		HoldPositionTimeout = 120.0,       -- How long to hold position
		AttackTimeout = 60.0,              -- How long to maintain attack objective
	},

	-- =============================================
	-- Voice Settings (Phase 3)
	-- =============================================
	Voice = {
		Enabled = false,                   -- Enable TTS responses
		TTSProvider = "elevenlabs",        -- elevenlabs, openai, local
		STTProvider = "whisper",           -- whisper, local
		LLMProvider = "claude",            -- claude, openai, local
		ProximityChat = true,              -- Use proximity-based voice
		ProximityRadius = 50.0,            -- Meters for voice audibility
		VoiceVolume = 0.8,                 -- Voice volume (0.0 - 1.0)

		-- Voice personality settings
		Personalities = {
			Default = {
				Voice = "adam",            -- ElevenLabs voice ID
				Pitch = 1.0,
				Speed = 1.0,
			},
			Medic = {
				Voice = "rachel",
				Pitch = 1.1,
				Speed = 1.1,
			},
			Support = {
				Voice = "sam",
				Pitch = 0.9,
				Speed = 0.95,
			},
		},
	},

	-- =============================================
	-- LLM Settings (Phase 3)
	-- =============================================
	LLM = {
		Enabled = false,                   -- Enable LLM command interpretation
		Provider = "claude",               -- claude, openai
		Model = "claude-3-haiku-20240307", -- Model to use for command interpretation
		MaxTokens = 100,                   -- Max tokens for response
		Temperature = 0.3,                 -- Low temperature for consistent responses

		-- System prompt for command interpretation
		SystemPrompt = [[
You are a tactical AI interpreting voice commands for a squad of soldiers in a military simulation.
Convert the player's natural language command into one of these action types:
- FOLLOW_ME: Player wants bots to follow them
- HOLD_POSITION: Player wants bots to stay in place
- MOVE_TO: Player wants bots to move to a location
- ATTACK: Player wants bots to attack a target
- DEFEND: Player wants bots to defend a position
- CEASE_FIRE: Player wants bots to stop shooting
- OPEN_FIRE: Player wants bots to engage freely
- SUPPRESS: Player wants bots to provide suppressive fire
- FLANK_LEFT: Player wants bots to flank left
- FLANK_RIGHT: Player wants bots to flank right
- REQUEST_MEDIC: Player needs medical assistance
- REQUEST_AMMO: Player needs ammunition
- UNKNOWN: Cannot interpret the command

Respond with JSON: {"action": "ACTION_TYPE", "target": "optional target description"}
]],
	},

	-- =============================================
	-- Performance Settings
	-- =============================================
	Performance = {
		UpdateInterval = 0.5,              -- Seconds between squad coordination updates
		MaxBotsUpdatedPerFrame = 4,        -- Limit bot updates per frame
		EnablePathCaching = true,          -- Cache pathfinding results
		PathCacheTimeout = 5.0,            -- Seconds before path cache expires
	},

	-- =============================================
	-- Tactical AI Settings (Phase 2)
	-- =============================================
	Tactics = {
		-- Suppression
		SuppressionEnabled = true,
		SuppressionDecayRate = 0.15,       -- Per second
		MaxSuppressionLevel = 1.0,
		SuppressionAccuracyPenalty = 0.5,  -- 50% accuracy when fully suppressed
		SuppressionSpeedPenalty = 0.3,     -- 30% speed when fully suppressed

		-- Cover
		CoverSeekingEnabled = true,
		CoverSearchRadius = 20.0,          -- Meters to search for cover
		MinCoverTime = 2.0,                -- Min seconds in cover before moving
		PeekDuration = 1.5,                -- Seconds to peek from cover

		-- Bounding Overwatch
		BoundingOverwatchEnabled = true,
		BoundOverwatchDistance = 15.0,     -- Distance for each bound
		OverwatchDuration = 3.0,           -- Seconds to overwatch before moving

		-- Room Clearing
		RoomClearingEnabled = true,
		StackSpacing = 1.0,                -- Meters between stack members
		EntryDelay = 0.3,                  -- Seconds between entry
		RoomSweepTime = 2.0,               -- Seconds to clear room

		-- Ambush
		AmbushEnabled = true,
		AmbushTriggerDistance = 25.0,      -- Meters
		KillZoneLength = 50.0,
		KillZoneWidth = 30.0,

		-- Patrol
		PatrolEnabled = true,
		PatrolHoldTime = 5.0,              -- Seconds at each waypoint
		PatrolScanTime = 2.0,              -- Seconds to scan at waypoint
	},

	-- =============================================
	-- Personality Settings (Phase 4)
	-- =============================================
	Personality = {
		Enabled = true,
		VariationRange = 0.1,              -- ±10% trait variation
		MoraleDecayRate = 0.01,            -- Per second toward base morale

		-- Morale effects
		MoraleKillBoost = 0.1,
		MoraleDeathPenalty = 0.15,
		MoraleTeammatePenalty = 0.1,
		MoraleObjectiveBoost = 0.15,
	},

	-- =============================================
	-- Debug Settings
	-- =============================================
	Debug = {
		Enabled = false,
		LogTactics = true,
		LogVoice = true,
		LogFormations = false,
		ShowDebugMarkers = false,
		VerboseLogging = false,
	},
}

-- Make config globally accessible
if g_RMFunBotsConfig == nil then
	g_RMFunBotsConfig = Config
end

return Config
