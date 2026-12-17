-- rm-funbots: RealityMod and rm-commander on top of fun-bots, through fun-bots' cross-mod API (Events 'FunBots:*',
-- listed at the top of fun-bots' ext/Server/PluginManager.lua). fun-bots stays a generic bot mod; everything that
-- knows RealityMod or rm-commander lives here. Every module works without RealityMod; without fun-bots they idle.
--
-- Loaded:
--   Executor/CommanderExecutor  rm-commander's orders (RMCommander:*) carried out as fun-bots commands
--   Executor/RMSpawn            bots spawn through RealityMod while it runs; RM weapon names for fun-bots' read-back
--   Executor/BotDebugRelay      rm-commander's bot debug view
--
-- Not loaded yet (a follow-up ports them onto the cross-mod API; until then they would fail in this Lua state):
--   SquadAI/SquadLeaderAI, SquadAI/CommanderAI  the RM squad doctrine and the AI commander (moved out of fun-bots;
--                                               they read fun-bots' bots directly). Offline tests: tools/test-*.lua
--   RMFunBotsServer.lua and its Core/, Adapters/, AI/, Commands/, Voice/ modules (the first, Aug 2026 design)

require('Executor/CommanderExecutor')
require('Executor/RMSpawn')
require('Executor/BotDebugRelay')
