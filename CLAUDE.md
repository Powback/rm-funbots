# RM-FunBots - Claude Development Guide

## What runs today (2026-12)

fun-bots is a generic bot mod; everything that knows RealityMod or rm-commander lives here. A VU mod has its own Lua
state, so this mod reaches fun-bots only through fun-bots' cross-mod API: Events named `FunBots:*`, listed at the top
of fun-bots' `ext/Server/PluginManager.lua` (it cannot `require('PluginManager')`; the Aug 2026 design below assumed it
could, and never ran).

Loaded (`ext/Server/__init__.lua`; the full table, what is not ported yet and the triage of the Aug 2026 modules:
`docs/STATUS.md`):

| | |
|---|---|
| `SquadAI/Bots.lua` | game clock, bot detection, squad members, one `FunBots:Command` per bot, tagged `sq<orderId>.<n>` |
| `SquadAI/SquadLeaderAI.lua` | the RM squad doctrine: gather, move in a wedge, posts at the objective, care, rally, FOB, contact reports, human squad leaders' markers, kits by squad role |
| `SquadAI/CommanderAI.lua` | the AI commander of a team without a human one, from RealityMod's `RMCommander:RMState` |
| `Executor/CommanderExecutor.lua` | rm-commander's orders (`RMCommander:Order`/`OrderCancel` -> `OrderStatus`/`UnitOrder`) carried out as fun-bots commands (`FunBots:Command`); automatic orders go to the SquadLeaderAI, a human order takes the squad from it. rm-commander's events are unchanged. |
| `Executor/RMSpawn.lua` | while RealityMod publishes `RMCommander:RMState`, bots spawn through RM (`FunBots:SpawnExternally` lease, `RMCommander:SpawnBot` with the squad role's kit); RM's gadget asset names go to fun-bots' weapon read-back (`FunBots:WeaponAliases`) |
| `Executor/BotDebugRelay.lua` | rm-commander's bot debug view (`RMCommander:BotDebugMode`/`BotDebug` <-> `FunBots:DebugMode`/`BotDebug`) |

Not loaded: `SquadAI/legacy/` (the versions that ran inside fun-bots; vehicles, contact drill, AT hunt and the frozen
report are not ported yet; offline tests `tools/test-{armour,at-hunt,contact-drill,frozen,human-sl,rides}.lua` run
against them), and the first design (`RMFunBotsServer.lua`, `Core/`, `Adapters/`, `AI/`, `Commands/`, `Voice/`,
`ext/Client`), triaged in `docs/STATUS.md`. Offline tests: `tools/test-*.lua` under Lua 5.4 (vu-devenv `./dev lua run`).

Works without RealityMod (fun-bots then spawns the bots itself). Test loop: vu-devenv, `--mods commander` (fun-bots +
rm-funbots + rm-commander), rm-commander's bot-order check, and with RealityMod staged the `squad-ai` and
`debug-relay` checks (`contrib/devenv/rm-commander/README.md` there).

## Overview

The rest of this file describes the first (Aug 2026) design. It never ran; `docs/STATUS.md` says which parts are
duplicated by the loaded modules above and in what order the rest could come up. Its four phases:

- **Phase 1**: Core integration (spawn, kit, squad adapters)
- **Phase 2**: Tactical AI (suppression, cover, bounding overwatch, room clearing, ambush, patrol)
- **Phase 3**: Voice integration (TTS/STT/LLM via MCP server)
- **Phase 4**: Advanced AI (behavior trees, personalities, dynamic morale)

## Architecture

```
┌─────────────────┐    ┌─────────────────┐    ┌─────────────────────┐
│   RealityMod    │◄───│    FunBots      │◄───│    rm-funbots       │
│                 │    │  + PluginMgr    │    │                     │
│ - SquadManager  │    │                 │    │ - RMFunBotsPlugin   │
│ - SpawnPointMgr │    │ - BotSpawner    │    │ - Adapters/*        │
│ - KitLimitMgr   │    │ - BotManager    │    │ - AI/Tactics/*      │
│ - FobManager    │    │ - GameDirector  │    │ - AI/Behavior/*     │
│ - RallyPointMgr │    │ - Bot/*         │    │ - Voice/*           │
│ - SLMarkerMgr   │    │                 │    │                     │
└─────────────────┘    └─────────────────┘    └─────────────────────┘
                                                        │
                                                        ▼
                                              ┌─────────────────────┐
                                              │  MCP Voice Bridge   │
                                              │  (Node.js server)   │
                                              │ - TTS (ElevenLabs)  │
                                              │ - STT (Whisper)     │
                                              │ - LLM (Claude)      │
                                              └─────────────────────┘
```

## File Structure

```
rm-funbots/
├── mod.json                           # VU mod manifest
├── README.md                          # User documentation
├── CLAUDE.md                          # This file
├── ext/
│   ├── Shared/
│   │   ├── Config.lua                 # All configurable settings
│   │   └── Utilities.lua              # Helper functions
│   ├── Server/
│   │   ├── __init__.lua               # Entry point
│   │   ├── RMFunBotsManager.lua       # Main manager (integrates all systems)
│   │   ├── Core/
│   │   │   └── RMFunBotsPlugin.lua    # FunBots plugin registration
│   │   ├── Adapters/
│   │   │   ├── SpawnAdapter.lua       # FOB/Rally spawn integration
│   │   │   ├── KitAdapter.lua         # Kit limitation integration
│   │   │   └── SquadAdapter.lua       # Squad/marker integration
│   │   ├── AI/
│   │   │   ├── SquadCoordinator.lua   # Formation & task management
│   │   │   ├── CommandHandler.lua     # TacRose command processing
│   │   │   ├── Tactics/
│   │   │   │   ├── TacticsManager.lua     # Central tactical coordinator
│   │   │   │   ├── SuppressionManager.lua # Suppression effects
│   │   │   │   ├── BoundingOverwatch.lua  # Cover/move tactics
│   │   │   │   ├── CoverSystem.lua        # Cover-seeking behavior
│   │   │   │   ├── VehicleCoordinator.lua # Vehicle crew/convoy
│   │   │   │   ├── RoomClearing.lua       # CQB room entry
│   │   │   │   ├── AmbushSystem.lua       # Ambush setup/execution
│   │   │   │   └── PatrolSystem.lua       # Patrol behaviors
│   │   │   ├── Communications/
│   │   │   │   └── RadioComms.lua         # Squad radio system
│   │   │   └── Behavior/
│   │   │       ├── BehaviorTree.lua       # Modular behavior system
│   │   │       └── PersonalitySystem.lua  # Bot personalities/morale
│   │   ├── Commands/
│   │   │   └── PlayerCommandHandler.lua   # Player command processing
│   │   └── Voice/
│   │       └── VoiceBridge.lua        # TTS/STT/LLM integration
│   └── Client/
│       ├── __init__.lua               # Client entry point
│       ├── Voice/
│       │   └── VoiceCapture.lua       # Voice recording (PTT)
│       ├── UI/
│       │   └── CommandMenu.lua        # Player command menu
│       └── ui/
│           └── main.html              # Voice + command menu UI

mcp-voice-bridge/                      # Separate Node.js server
├── package.json
├── tsconfig.json
├── .env.example
├── README.md
└── src/
    ├── index.ts                       # WebSocket/HTTP server
    └── services/
        ├── tts.ts                     # Text-to-Speech
        ├── stt.ts                     # Speech-to-Text
        ├── llm.ts                     # LLM command interpretation
        └── voice-manager.ts           # Voice assignment
```

## Key Concepts

### Singleton Pattern
All modules use the singleton pattern:
```lua
if g_ModuleName == nil then
    g_ModuleName = ModuleName()
end
return g_ModuleName
```

### Hook System
FunBots uses a plugin/hook system. Hooks allow rm-funbots to override default behavior:
```lua
m_PluginManager:AddHook("BotSpawner:GetSpawnPoint", function(teamId, squadId)
    return SpawnAdapter:GetSpawnPoint(teamId, squadId)
end, 100)
```

### Event System
VU Events for communication:
```lua
Events:Subscribe('EventName', self, self.OnEvent)
Events:Dispatch('RMFunBots:CustomEvent', data)
NetEvents:Send('RMFunBots:ServerToClient', data)
NetEvents:Subscribe('RMFunBots:ClientToServer', self, self.OnNetEvent)
```

## Module Reference

### TacticsManager
Central coordinator for all tactical behaviors:
- Tracks squad tactical states (situation, mode)
- Orchestrates flanking maneuvers, assaults
- Integrates suppression, cover, bounding overwatch

### SuppressionManager
Handles bullet suppression:
- Tracks suppression levels per bot
- Applies accuracy/speed penalties
- Manages suppressive fire tasks

### CoverSystem
Intelligent cover-seeking:
- Cover types: Low, High, Concealment, Prone
- Scores positions based on threat direction
- Manages peek behavior

### BoundingOverwatch
Tactical movement with alternating elements:
- Splits squad into Element A and B
- One moves while other overwatches
- Supports "successive" and "alternating" modes

### VehicleCoordinator
Vehicle crew and convoy management:
- Role assignment (driver, gunner, commander, passengers)
- Vehicle behaviors (patrol, attack, support, transport)
- Convoy formation and following

### RoomClearing
Dynamic CQB entry:
- Stack formation at entry
- Techniques: point_man, two_man, dynamic
- Sector clearing assignments

### AmbushSystem
Ambush setup and execution:
- Types: linear, l_shaped, v_shaped, box, hasty
- Phases: setup, ready, triggered, exploitation, withdrawal
- Automatic fire coordination

### PatrolSystem
Area and route patrols:
- Types: point, area, perimeter, random, route
- Formations: file, wedge, line, staggered, diamond
- Behaviors: relaxed, alert, combat, stealth

### BehaviorTree
Modular behavior system:
- Node types: Selector, Sequence, Parallel, Decorator, Action, Condition
- Pre-built trees for combat archetypes
- Blackboard for state sharing

### PersonalitySystem
Bot personalities and morale:
- Archetypes: Veteran, Aggressive, Defensive, Sniper, Support, Leader, Rookie, Elite
- Traits: Aggression, Caution, Teamwork, Initiative, Discipline, Accuracy, Reaction, Morale
- Dynamic morale based on combat events

### VoiceBridge
TTS/STT/LLM integration:
- Connects to MCP voice bridge server
- Queues TTS requests with priority
- Processes voice commands through LLM
- Proximity-based audio delivery

### CommandMenu (Client)
Player command interface:
- **T key**: Open full command menu
- **G key (hold)**: Quick command wheel
- Categories: Movement, Combat, Formation, Tactical
- Target selection mode for position-based commands
- Console command: `rmfb_cmd <command> [target] [x y z]`

### PlayerCommandHandler (Server)
Processes player commands:
- Validates player permissions (squad leader or member)
- Routes commands to tactical systems
- Sends acknowledgments with TTS responses
- Supports: follow_me, move_to, hold_position, attack, defend, suppress, formations, flank, ambush, breach, patrol

## Configuration

All settings in `ext/Shared/Config.lua`:

| Section | Key Settings |
|---------|--------------|
| Squad | MaxBotsPerSquad, PreferHumanSquads |
| Spawn | PreferRallyPoints, weights |
| Kit | UseRMKitLimits, TargetComposition |
| Formation | DefaultFormation, Spacing |
| Combat | EngageOnSight, SuppressiveFireEnabled |
| Commands | RespondToTacRose, RespondToVoice |
| Voice | Enabled, TTSProvider, ProximityRadius |
| LLM | Enabled, Model, SystemPrompt |
| Tactics | SuppressionEnabled, CoverSeekingEnabled, etc. |
| Personality | Enabled, VariationRange, MoraleDecayRate |
| Debug | LogTactics, LogVoice, VerboseLogging |

## Console Commands

| Command | Description |
|---------|-------------|
| `rmfb_enable [0/1]` | Enable/disable RM-FunBots |
| `rmfb_debug` | Toggle debug mode |
| `rmfb_stats` | Show bot statistics |
| `rmfb_order <team> <squad> <order>` | Send squad order |
| `rmfb_voice_enable [0/1]` | Enable/disable voice |
| `rmfb_cmd <command> [target] [x y z]` | Send bot command |

## Player Commands

Available commands via the command menu (T key) or quick wheel (hold G):

| Category | Commands |
|----------|----------|
| Movement | follow_me, move_to, hold_position, fall_back, regroup |
| Combat | attack, defend, suppress, cease_fire, open_fire |
| Formation | form_column, form_line, form_wedge, form_diamond, spread_out, tighten_up |
| Tactical | flank_left, flank_right, ambush, breach, bounding, patrol |

## Development Workflow

1. **Setup**: Install FunBots + RealityMod + rm-funbots
2. **Voice Bridge**: `cd mcp-voice-bridge && npm install && npm start`
3. **Testing**: Start VU server, check logs for `[RMFunBots]`
4. **Debug**: Use console commands and config debug flags

## Adding New Features

### New Tactical Behavior
1. Create file in `ext/Server/AI/Tactics/`
2. Use singleton pattern
3. Add to `__init__.lua` requires
4. Integrate with `TacticsManager`

### New Voice Command
1. Add to LLM system prompt in `llm.ts`
2. Add quick-parse pattern if common
3. Handle in `RMFunBotsManager:OnVoiceCommand()`

### New Personality Archetype
1. Add to `ARCHETYPE_TRAITS` in `PersonalitySystem.lua`
2. Add kit-archetype mapping if needed
3. Test trait values for balance

## API Quick Reference

### Utilities
```lua
g_RMFunBotsUtilities:GetBotsInSquad(teamId, squadId)
g_RMFunBotsUtilities:GetDirection(from, to)
g_RMFunBotsUtilities:RotateY(vector, angle)
g_RMFunBotsUtilities:GetFormationPositions(center, dir, type, count, spacing)
g_RMFunBotsUtilities:GetThreatDirection(bot)
g_RMFunBotsUtilities:CountEnemiesNearPosition(teamId, pos, radius)
```

### TacticsManager
```lua
g_TacticsManager:SetSquadMode(teamId, squadId, mode)
g_TacticsManager:StartAssault(teamId, squadId, target)
g_TacticsManager:StartFlankingManeuver(teamId, squadId, direction, target)
```

### SuppressionManager
```lua
g_SuppressionManager:AddSuppression(botName, amount)
g_SuppressionManager:IsSuppressed(botName)
g_SuppressionManager:StartSuppressiveFire(bot, target, duration)
```

### CoverSystem
```lua
g_CoverSystem:FindCover(bot, threatDir, maxDist)
g_CoverSystem:MoveToCover(bot, coverPos)
g_CoverSystem:StartPeek(botName, duration)
```

### PersonalitySystem
```lua
g_PersonalitySystem:AssignPersonality(bot, archetype)
g_PersonalitySystem:GetTrait(bot, traitName)
g_PersonalitySystem:GetMorale(bot)
g_PersonalitySystem:ShouldEngage(bot, distance)
```

### RadioComms
```lua
g_RadioComms:ReportContact(bot, enemyPos, count)
g_RadioComms:ReportMoving(bot, destination)
g_RadioComms:Acknowledge(bot)
```

### PlayerCommandHandler
```lua
-- Commands are sent via NetEvents from client
NetEvents:Send('RMFunBots:PlayerCommand', {
    command = "follow_me",  -- Command ID
    target = "all",         -- "all" or specific bot name
    position = {x=0, y=0, z=0}, -- Optional for position-based commands
})
```
