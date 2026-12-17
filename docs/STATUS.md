# rm-funbots: what runs, what is left (2026-12-17)

rm-funbots is a VU mod with its own Lua state. It reaches fun-bots only through fun-bots' cross-mod API (`FunBots:*`
events, listed at the top of fun-bots' `ext/Server/PluginManager.lua`), RealityMod and rm-commander only through
`RMCommander:*` events, and everything else through the engine (players, soldiers, squads, raycasts). It can neither
`require` a fun-bots file nor read a fun-bots bot's fields.

## Loaded (`ext/Server/__init__.lua`)

| module | what it does | how it is proven |
|---|---|---|
| `SquadAI/Bots.lua` | game clock, bot detection (`onlineId == 0`), squad members, one `FunBots:Command` per bot (`move`, `move` + `direct`, `follow`, `hold`, `release`) tagged `sq<orderId>.<n>` | `tools/test-squad-ai.lua`; live below |
| `SquadAI/SquadLeaderAI.lua` | the squad doctrine on the cross-mod API: gather (members follow the leader), move (leader routed, members on its trail, stragglers routed back, the leader halts up to 15 s for a squad that fell behind), engage (posts on a ring, leader in the middle, `done`), hold, care (revive / heal / resupply over RM events), rally, FOB drop, contact report, human squad leaders (follow the human, or carry out the SL marker), kits by squad role | `tools/test-squad-ai.lua`; vu-devenv `rmc_orders.py squad-ai` |
| `SquadAI/CommanderAI.lua` | the AI commander from RealityMod's `RMCommander:RMState`: hold in PreGame, attack / defend / FOB along the AAS lane, mutual support on contact, yields 150 s to a human commander | `tools/test-squad-ai.lua`; `rmc_orders.py squad-ai` |
| `Executor/CommanderExecutor.lua` | rm-commander's orders -> `FunBots:Command`; automatic orders -> SquadLeaderAI (status under the order id); a human order releases that squad from the AI; `sq<orderId>` commands -> `RMCommander:UnitOrder` | rm-commander `server-check` (bot-order); `test-squad-ai.lua` |
| `Executor/RMSpawn.lua` | bots spawn through RealityMod while it publishes its state, with their squad role's kit; RM gadget names as weapon aliases for fun-bots' read-back | server log `[CommanderExecutor] weapons read from a RealityMod soldier (<kit>)` |
| `Executor/BotDebugRelay.lua` | rm-commander's debug view (`RMCommander:BotDebugMode` <-> `FunBots:DebugMode`, rows with `cmd<id>` renamed `rmc<id>`) | `rmc_orders.py debug-relay` |

The old in-fun-bots versions of the squad AI are kept, not loaded, in `SquadAI/legacy/` (their offline tests
`tools/test-{armour,at-hunt,contact-drill,frozen,human-sl,rides}.lua` still run against them); they are the
reference for the parts below that are not ported yet.

## SquadLeaderAI: not ported yet (legacy only)

| part | needs from fun-bots | proposed order | check that would prove it |
|---|---|---|---|
| contact drill (base of fire, flank, bounds, cover, fall back) | who each bot shoots at and whether it sees the enemy (fun-bots publishes it only in `FunBots:BotDebug` rows while debug mode is on: a generic always-on `FunBots:BotState` sample, or a `FunBots:Sightings` event), cover points (a nav-mesh query command) and a "move while firing / move while pinned" option on `move` (`Manoeuvre`, `MovePinned` exist in-process in `BotCommands:CommandBot`) | 1 | `test-contact-drill.lua` ported; live: squad_report `contact` followed by `clear`/`taken`, members spread into base-of-fire + manoeuvre (two groups > 15 m apart) within 30 game s |
| frozen-member report | the bot's pending way-points (a `FunBots:BotState` sample with the route length) | 2 | `test-frozen.lua` ported; live: no member stands > 45 game s with a route pending |
| transport rides | `enter` / `exit` vehicle commands and vehicle routing (`BotCommands:RouteVehicle` exists in-process: a `drive` command kind), the driver's progress | 3 | `test-rides.lua`; live: a squad with an objective > 280 m away mounts a transport and dismounts within 60 m of it |
| armour crews | rides + RM key claims (already RM events) + Crewman kit (KitFor) | 4 (then `ARMOUR_CREWS = true` in CommanderAI) | `test-armour.lua`; live: a crew claims a key, mounts and overwatches 80-140 m from the objective |
| launcher hunt (AT) | the bot's gadget (fun-bots' `FunBots:BotLoadout` summary has it) and "fire at that vehicle" | 5 | `test-at-hunt.lua`; live: a launcher bot hits an enemy vehicle |
| wrecks / narrow passages | the vehicle route-danger hook (`BotCommands:VehicleRouteDanger`) is in-process only: an event-fed danger list | with 3 | `test-rides.lua` |

## Aug 2026 design (`RMFunBotsServer.lua` and its modules): triage

None of these load in rm-funbots' Lua state as written: every file uses fun-bots' `Logger` class, and most `require`
fun-bots files (`BotManager`, `PluginManager`) or read RealityMod's globals (`g_ServerSquadManager`, ...), which live in
other Lua states. They were never run (no `ext/Client/__init__.lua` either). What they act on is mostly `bot._Shoot`
and computed positions nobody consumes.

| module | loads? | needs from fun-bots / RM | duplicated by | proposal | check that would prove it |
|---|---|---|---|---|---|
| `Core/RMFunBotsPlugin.lua` | no (`require('PluginManager')`) | in-process hooks | `Executor/*` (cross-mod API) | delete | - |
| `Adapters/SpawnAdapter.lua` | no (RM globals `g_ServerSpawnPointManager`, `g_FobManager`, `g_RallyPointManager`) | RM spawn points | `Executor/RMSpawn` (RealityMod's own CommanderSpawner spawns the bot) | delete | - |
| `Adapters/KitAdapter.lua` | no (`g_ServerKitLimitationManager`, `g_KitHelper`) | RM kit limits | `SquadLeaderAI:KitFor` + RealityMod applying its limits on `RMCommander:SpawnBot` | delete | - |
| `Adapters/SquadAdapter.lua` | no (`BotManager`, `g_ServerSquadManager`, `g_ServerSLMarkerManager`) | squads, SL markers | engine squads + `RMCommander:SLOrder` in SquadLeaderAI | delete | - |
| `AI/SquadCoordinator.lua` | no (`BotManager`) | bot objects | SquadLeaderAI (formation, tasks) | delete | - |
| `AI/CommandHandler.lua` | no (`BotManager`; TacRose NetEvents) | bot objects | SquadLeaderAI (SL markers via RealityMod) | delete | - |
| `AI/Tactics/SuppressionManager.lua` | no (`BotManager`; `Bullet:EntityCollision`) | per-bot suppression (fun-bots has its own `Suppression.lua`) | fun-bots' suppression | delete; contact drill reads fun-bots' value once published | - |
| `AI/Tactics/CoverSystem.lua` | no (`BotManager`) | cover points | legacy contact drill (`_CoverFor`) | port inside the contact drill (step 1) | contact drill check |
| `AI/Tactics/BoundingOverwatch.lua` | no (`BotManager`) | bot objects | legacy contact drill (bounds) | as above | contact drill check |
| `AI/Tactics/VehicleCoordinator.lua` | no (`BotManager`) | vehicle entry | legacy rides / armour | port with rides (step 3) | rides check |
| `AI/Tactics/TacticsManager.lua` | no (wrong `require` paths `Server/AI/...`, `g_RMFunBotsUtilities`) | all of the above | SquadLeaderAI | delete | - |
| `AI/Tactics/AmbushSystem.lua`, `PatrolSystem.lua`, `RoomClearing.lua` | no (`Logger`); otherwise only `Shared/Utilities` and engine events | bot objects to move (they set `_Shoot` / way modes) | nothing | later (after the drill), as SquadLeaderAI behaviours issuing `FunBots:Command`s: patrol for an idle squad first (cheapest, visible) | idle squad patrols between 2+ points (unit samples), no squad idles > 60 game s |
| `AI/Behavior/BehaviorTree.lua` | no (`Logger`), else self-contained | none | SquadLeaderAI phases | park (not needed by the phase machine) | - |
| `AI/Behavior/PersonalitySystem.lua` | no (`Logger`) | per-bot skill knobs (fun-bots config per bot) | nothing | park until fun-bots exposes per-bot skill | - |
| `AI/Communications/RadioComms.lua` | no (`Logger`) | none | `RMCommander:SquadReport` (rm-commander's radio log) | delete; extend SquadReport kinds instead | squad_report rows of each kind |
| `Commands/PlayerCommandHandler.lua` + client `ui/CommandMenu.lua` | no (`Logger`, no client `__init__.lua`) | `FunBots:Command` | rm-commander's browser orders + RealityMod's SL markers | park; an in-game menu would issue rm-commander orders | client e2e: menu order -> bot_order row -> squad moves |
| `Voice/VoiceBridge.lua` + client `Voice/VoiceCapture.lua` | no (`Logger`); the HTTP call is commented out; the `mcp-voice-bridge/` server the README describes is not in this repo | STT, LLM, TTS | nothing | park. It would need: an STT service and a TTS voice (fleet services, no key in the mod or repo), and the LLM call through the fleet's `claude-auth` proxy (`ANTHROPIC_BASE_URL=http://claude-auth.pow`, a tenant secret from the deployment, never a raw API key); the LLM's output = an rm-commander order (issue_order), so it reuses the order path above | voice line -> order row -> squad moves, recorded |

Proposed order to bring things up: contact drill (with cover + bounds) -> frozen report -> rides -> armour (turn
`ARMOUR_CREWS` on) -> AT hunt -> patrol for idle squads -> in-game menu -> voice. Deletions can go first, in one change.

## Live results (2026-12-17, x86_64 Linux GPU host, native VU server on a private slot, vu-devenv `funbots-plugin-split`)

fun-bots `generic-plugins-2`, rm-funbots `squad-ai`, rm-commander `worktree-commander-v1`, GameplayProbe. Evidence on the
GPU host under `~/rmfb-split/evidence/`.

- **Run A** (MP_001 ConquestLarge0, no RealityMod, 4 bots a side): loads without Lua errors. rm-commander `bot-order`
  (a human order through CommanderExecutor): 3 PASS of 4. Order 2 BOT_Logan 20.6 m: `executing` 1.0 s, `done` 4.1 s /
  4.0 game s, 0.58 m; order 3 20.2 m: `done` 3.0 game s, 1.34 m; order 4 20.4 m: `done` 5.0 game s, 1.46 m. The fail
  (order 1, 22.8 m) was the target off the walk mesh: "closest reachable point is 26 m from the target", final 26.2 m.
  `debug-relay` PASS: order 5, the bot's `bot_route` row `rmc5` (8 points) 1.0 game s after the order, gone 1 game s
  after debug off.
- **Run B** (XP1_001 AdvanceAndSecureStd with RealityMod, 15 bots a side, squads of 5): bots spawn through RealityMod
  with their role's kit, read back from the soldier (`kit asked: Medic` -> AK74, Medkit, Defib; `LightAntiTank` ->
  RPG7 / SMAW; `SquadLeader` -> M9, SOFLAM_PDA; `AutomaticRifleman` -> Ammobag, Repairtool). CommanderAI: hold orders
  in PreGame, then attack / defend along the lane (e.g. team 1 squads 1+2 attack, squad 3 defends), SquadLeaderAI
  reports `executing` "<leader> leads 5" and `done` "<leader> at <flag> with 5"; rallies placed.
- **`squad-ai`** (rm-commander e2e, 240 game s): first run with members on wedge slots FAIL: leaders 150-506 m closer,
  members on the order 100%, but median member spread 45-92 m (the direct slot moves stop-go: members arrive, stand,
  fall further behind). With trail-following + leader halts: PASS, 4 of 9 squad orders within the 30 m spread rule
  (team 2: 18.2 / 19.3 / 21.7 / 24.6 m while the leader moved 51-485 m), all orders 100% on the order, 6 orders
  `done` with all 5 members at the flag; team 1 still 42.6-66.2 m (next: halt earlier / on the median, and a
  `FunBots:BotState` sample to see why some members lag: suppression, combat or route).

### Squads move together (strict `squad-ai`, 2026-12-17 night)

Rule (vu-devenv `rmc_orders.py` `judge_squad_orders`): an order passes when the median member distance to the leader is
<= 30 m in >= 80 % of its samples after catch-up; the check passes when >= 80 % of the judged orders pass and every team
passes >= 50 %. The earlier PASS (any one order) rejudged: FAIL, 4 of 9, team 1 0 of 3.

Why team 1 lagged (fun-bots `FunBots:BotState` samples, `[SquadLeaderAI] trace` lines; no member was fighting): RealityMod's
CommanderSpawner picks a random base spawn point, and team 1 on XP1_001 has two about 210 m apart, so a squad leader
often started 200-250 m from its squad. The gather had the members follow it (fun-bots' following needs a trail: they
stood) and left after 20 s. Then members move at the leader's speed, so a gap only closes while it halts; the 15 s halt
kept squads at 30-66 m. Smaller causes: trail points with no throttle recorded as SlowCrouch (followers crawled at
0.8 m/s), and a straggler switched to follow at 30 m started an empty trail and stood behind a halted leader.
Fix: gather at the squad's medoid (far bots routed there), pace the leader by the median (halt > 22 m, go <= 12 m or
when it stops shrinking for 8 s), rejoin the trail at 15 m, route still followers; fun-bots (generic): real speed for
no-throttle points, no crawling when > 10 m behind, walk up to the last trail point.

Results, XP1_001 AdvanceAndSecureStd, RealityMod, 15 a side, server-check (squad-ai, debug-relay, bot-order), two
consecutive runs: squad-ai PASS 9/9 and 9/9 (run 1 medians 9.8-20.3 m, team 1 order 8199 85 % within; run 2 medians
8.2-17.9 m, every order 100 % within), debug-relay PASS twice (row `rmc<id>` 1 game s after the order), bot-order PASS
twice (0.89 m, 1.46 m, ~6 s). Evidence `~/rmfb-split/evidence/final1`, `final2`.

AutomaticRifleman read-back (M4A1/AK74 + Ammobag + Repairtool + 3 grenades): that is RealityMod's Rifleman kit. RealityMod's
AutomaticRifleman (US: M249, RU: RPK74M, + Ammobag, RepairKit, smoke, bandage) has `minSquadMembersCount = 4`
(ServerKitLimitationManager refuses it below that); the AR role is the squad's 3rd bot, which spawns while the squad
has 3 (logged: "kit asked AutomaticRifleman, RealityMod gave Rifleman (squad of 3)"). Respawns with a full squad can get
it. LightAntiTank (also min 4, the 4th bot) is granted. Open: ask for the role kit again once the squad is full.
