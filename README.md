# RM-FunBots

**Advanced AI Bot Integration for RealityMod (Venice Unleashed BF3)**

RM-FunBots bridges FunBots with RealityMod, adding realistic squad-based AI behavior, tactical movement, and voice command support.

## What runs today (2026-12)

fun-bots is a generic bot mod; everything that knows RealityMod or rm-commander lives here. A VU mod has its own Lua
state, so this mod reaches fun-bots only through fun-bots' cross-mod API: Events named `FunBots:*`, listed at the top
of fun-bots' `ext/Server/PluginManager.lua` (it cannot `require('PluginManager')`; the Aug 2026 design below assumed it
could, and never ran).

Loaded (`ext/Server/__init__.lua`):

| | |
|---|---|
| `Executor/CommanderExecutor.lua` | rm-commander's orders (`RMCommander:Order`/`OrderCancel` -> `OrderStatus`/`UnitOrder`) carried out as fun-bots commands (`FunBots:Command`). rm-commander's events are unchanged. |
| `Executor/RMSpawn.lua` | while RealityMod publishes `RMCommander:RMState`, bots spawn through RM (`FunBots:SpawnExternally` lease, `RMCommander:SpawnBot`); RM's gadget asset names go to fun-bots' weapon read-back (`FunBots:WeaponAliases`) |
| `Executor/BotDebugRelay.lua` | rm-commander's bot debug view (`RMCommander:BotDebugMode`/`BotDebug` <-> `FunBots:DebugMode`/`BotDebug`) |

Not loaded yet (follow-up: port onto the cross-mod API): `SquadAI/SquadLeaderAI.lua` and `SquadAI/CommanderAI.lua`
(the RM squad doctrine and AI commander, moved out of fun-bots; offline tests `tools/test-*.lua`, run with a Lua 5.4),
and the first design (`RMFunBotsServer.lua`, `Core/`, `Adapters/`, `AI/`, `Commands/`, `Voice/`, `ext/Client`).

Works without RealityMod (fun-bots then spawns the bots itself). Test loop: vu-devenv, `--mods commander` (fun-bots +
rm-funbots + rm-commander), rm-commander's bot-order check (`contrib/devenv/rm-commander/README.md` there).

## Features

### Phase 1: Core Integration ✅
- **Plugin System**: Non-invasive FunBots integration via hook system
- **Spawn Integration**: Bots spawn at FOBs and Rally Points
- **Kit Integration**: Bots respect RM kit restrictions
- **Squad Integration**: Bots respond to RM squad/marker system

### Phase 2: Tactical AI ✅
- **Suppression System**: Realistic suppression effects (accuracy, speed penalties)
- **Bounding Overwatch**: Alternating cover/move tactical movement
- **Cover System**: Intelligent cover-seeking behavior
- **Vehicle Coordination**: Crew management, convoys, transport missions
- **Room Clearing**: Dynamic entry techniques (2-man, 4-man, dynamic)
- **Ambush System**: L-shaped, V-shaped, linear, and box ambushes
- **Patrol System**: Area, perimeter, and route patrols with formations
- **Radio Communications**: Squad-based comms for coordination

### Phase 3: Voice Integration ✅
- **Text-to-Speech**: Bot voice responses (ElevenLabs, OpenAI)
- **Speech-to-Text**: Voice command recognition (Whisper)
- **LLM Integration**: Natural language command interpretation (Claude)
- **Proximity Chat**: Spatial audio for immersive communication

### Phase 4: Advanced AI ✅
- **Behavior Trees**: Modular behavior system for complex AI
- **Personality System**: Varied bot behaviors (aggressive, cautious, etc.)
- **Dynamic Morale**: Bots respond to combat events
- **Performance Optimization**: Throttled updates, efficient processing

## Installation

### Prerequisites
- Venice Unleashed Server
- [FunBots](https://github.com/Joe91/fun-bots) mod
- [RealityMod](https://github.com/BF3RM/RealityMod)

### Steps
1. Clone this repository to your VU server's `Mods` folder
2. Add `rm-funbots` to your `ModList.txt`
3. For voice features, set up the MCP Voice Bridge:
   ```bash
   cd mcp-voice-bridge
   npm install
   npm start
   ```
4. Configure `ext/Shared/Config.lua` as needed

## Configuration

Edit `ext/Shared/Config.lua`:

```lua
return {
    -- Spawning
    Spawn = {
        UseFOBs = true,
        UseRallies = true,
        RespawnDelay = 15,
    },

    -- Tactical AI
    Tactics = {
        BoundingOverwatchEnabled = true,
        SuppressionEnabled = true,
        CoverSeekingEnabled = true,
        -- ...
    },

    -- Voice
    Voice = {
        Enabled = true,
        MCPEndpoint = "http://localhost:3001",
        TTSProvider = "elevenlabs",
        -- ...
    },
}
```

## Console Commands

| Command | Description |
|---------|-------------|
| `rmfb_enable [0/1]` | Enable/disable RM-FunBots AI |
| `rmfb_debug` | Toggle debug mode |
| `rmfb_stats` | Show bot statistics |
| `rmfb_order <team> <squad> <order>` | Send order to squad |
| `rmfb_voice_enable [0/1]` | Enable/disable voice capture |

## Voice Commands

When using voice input (default PTT key: V):

| Command | Effect |
|---------|--------|
| "Move out" / "Move up" | Squad advances |
| "Hold position" | Squad holds current position |
| "Fall back" / "Retreat" | Squad retreats |
| "Suppress [target]" | Suppressive fire |
| "Flank left/right" | Flanking maneuver |
| "Breach" | Room clearing operation |
| "[Name], move to..." | Order specific bot |
| "Status report" | Squad reports status |

Bot names use NATO phonetic alphabet: Alpha, Bravo, Charlie, Delta, Echo, Foxtrot, Golf, Hotel.

## Architecture

```
rm-funbots/
├── ext/
│   ├── Server/
│   │   ├── __init__.lua          # Entry point
│   │   ├── RMFunBotsManager.lua  # Main manager
│   │   ├── Core/
│   │   │   └── RMFunBotsPlugin.lua  # FunBots integration
│   │   ├── Adapters/
│   │   │   ├── SpawnAdapter.lua  # FOB/Rally spawning
│   │   │   ├── KitAdapter.lua    # Kit restrictions
│   │   │   └── SquadAdapter.lua  # Squad integration
│   │   ├── AI/
│   │   │   ├── SquadCoordinator.lua
│   │   │   ├── CommandHandler.lua
│   │   │   ├── Tactics/
│   │   │   │   ├── TacticsManager.lua
│   │   │   │   ├── SuppressionManager.lua
│   │   │   │   ├── BoundingOverwatch.lua
│   │   │   │   ├── CoverSystem.lua
│   │   │   │   ├── VehicleCoordinator.lua
│   │   │   │   ├── RoomClearing.lua
│   │   │   │   ├── AmbushSystem.lua
│   │   │   │   └── PatrolSystem.lua
│   │   │   ├── Communications/
│   │   │   │   └── RadioComms.lua
│   │   │   └── Behavior/
│   │   │       ├── BehaviorTree.lua
│   │   │       └── PersonalitySystem.lua
│   │   └── Voice/
│   │       └── VoiceBridge.lua
│   ├── Client/
│   │   ├── __init__.lua
│   │   ├── Voice/
│   │   │   └── VoiceCapture.lua
│   │   └── ui/
│   │       └── main.html
│   └── Shared/
│       ├── Config.lua
│       └── Utilities.lua
├── mod.json
├── README.md
└── CLAUDE.md
```

## MCP Voice Bridge

The voice bridge is a separate Node.js service that handles TTS/STT/LLM:

```
mcp-voice-bridge/
├── src/
│   ├── index.ts
│   └── services/
│       ├── tts.ts      # Text-to-Speech (ElevenLabs, OpenAI)
│       ├── stt.ts      # Speech-to-Text (Whisper)
│       ├── llm.ts      # Command interpretation (Claude)
│       └── voice-manager.ts
├── package.json
└── tsconfig.json
```

### Environment Variables

```bash
ELEVENLABS_API_KEY=your_key
OPENAI_API_KEY=your_key
ANTHROPIC_API_KEY=your_key
PORT=3001
```

## Tactical Systems

### Suppression System
Bots experience realistic suppression effects when under fire:
- Reduced accuracy
- Slower movement
- Forced cover-seeking behavior

### Bounding Overwatch
Squads move tactically with alternating elements:
- One element moves while the other provides cover
- Automatic role swapping when positions are reached
- Supports "successive" and "alternating" modes

### Room Clearing
Dynamic room entry techniques:
- Stack formation at entry points
- Coordinated breaching
- Sector assignments for clearing
- Point man, number 2, security roles

### Ambush System
Set up various ambush types:
- Linear (all on one side)
- L-shaped (perpendicular elements)
- V-shaped (convergent fire)
- Box (four-sided kill zone)

### Patrol System
Multiple patrol behaviors:
- Point-to-point patrols
- Area patrols with random waypoints
- Perimeter patrols
- Formations: File, Wedge, Diamond, Staggered

## Personality System

Bots have individual personalities affecting behavior:

| Archetype | Traits |
|-----------|--------|
| Veteran | Balanced, experienced |
| Aggressive | High aggression, low caution |
| Defensive | High caution, holds positions |
| Sniper | High accuracy, patient |
| Support | High teamwork, suppressive |
| Leader | High initiative, discipline |
| Rookie | Learning, high morale |
| Elite | Excellent all-round |

Traits include: Aggression, Caution, Teamwork, Initiative, Discipline, Accuracy, Reaction, Morale

## Development

### Adding New Tactics

1. Create a new module in `ext/Server/AI/Tactics/`
2. Follow the singleton pattern:
   ```lua
   MyTactic = class('MyTactic')
   -- ...
   if g_MyTactic == nil then
       g_MyTactic = MyTactic()
   end
   return g_MyTactic
   ```
3. Import in `__init__.lua`
4. Integrate with `TacticsManager`

### Adding New Voice Commands

1. Update the LLM system prompt in `mcp-voice-bridge/src/services/llm.ts`
2. Add quick-parse patterns for common commands
3. Handle the command in `RMFunBotsManager:OnVoiceCommand()`

## Credits

- **FunBots**: Original bot framework by Joe91
- **RealityMod**: BF3 realism mod by the RM team
- **Venice Unleashed**: BF3 modding platform

## License

MIT License - see LICENSE file

## Contributing

Contributions welcome! Please submit pull requests to the main repository.
