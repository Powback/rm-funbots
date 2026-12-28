# Working on the bots without RealityMod

fun-bots and rm-funbots run on a normal Venice Unleashed server. Squads, the squad leaders and the AI commander work
there too: `SquadAI/StockConquest.lua` reads the flags of a normal Conquest round and hands them to the commander in the
shape RealityMod uses. What you change in the squad and commander logic works the same on a RealityMod server.

## Set up a server

1. Clone both mods into the server's `Admin/Mods`, with exactly these folder names:

       git clone https://github.com/Powback/fun-bots
       git clone https://github.com/Powback/rm-funbots

2. `Admin/ModList.txt`: `fun-bots` on one line, `rm-funbots` on the next.
3. `Admin/MapList.txt`: `MP_001 ConquestLarge0 1` (Grand Bazaar).
4. `Admin/Startup.txt`: `vars.maxPlayers 64`, more than bots and people together, else a person who drops out can't come back.
5. To let the bots play while nobody is on the server, set in your fun-bots folder (don't commit these):
   - `ext/Shared/Registry/Registry.lua`: `BOTS_WITHOUT_PLAYERS = true`
   - `ext/Shared/Config.lua`: `InitNumberOfBots = 24`, `MaxBotsPerTeamCl = 12`

Start with 12 bots per team; they fill squads of four, the size of a normal server (RealityMod has eight). The server log says what the squads do: look for `[CommanderAI]` and `[SquadLeaderAI]`.

## Where things are

| what | where |
|---|---|
| which flag a squad attacks or defends | `ext/Server/SquadAI/CommanderAI.lua` |
| how a squad moves, attacks, holds and regroups | `ext/Server/SquadAI/SquadLeaderAI.lua` |
| what a squad does when it is shot at | `ext/Server/SquadAI/ContactDrill.lua` |
| rides, armour, launchers | `Rides.lua`, `Armour.lua`, `LauncherHunt.lua` in the same folder |
| what one bot is told to do (move, follow, hold) | `ext/Server/SquadAI/Bots.lua` |
| aiming, shooting, walking, driving | fun-bots, `ext/Server/Bot/` and `BotCommands.lua` |

Every Venice Unleashed mod runs on its own. rm-funbots can't `require` a file of fun-bots or read a bot's fields, the two
only talk through the events listed at the top of fun-bots' `ext/Server/PluginManager.lua`. `docs/STATUS.md` says what runs
and what is still missing.

## Check a change

- Offline, in seconds, with plain Lua 5.4: `for t in tools/test-*.lua; do lua "$t"; done`. Add a test for what you change.
- Then on the server, a whole round, and look at the log for `frozen at` (a bot that got stuck) and Lua errors.
- Restart the server after a change. `modList.reloadExtensions` is quicker, but the two mods reload one after the other and
  the first one can still get answers from the old copy of the second; reload twice when something looks odd.

## Which repository

- Anything that is only about soldiers, vehicles, paths and shooting belongs in fun-bots.
- Squads, orders, strategy and everything RealityMod belongs in rm-funbots. No RealityMod code in fun-bots.
- One topic per pull request, with what you changed, what you tested and what you didn't.
