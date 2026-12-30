-- rm-funbots: RealityMod and rm-commander on top of fun-bots, through fun-bots' cross-mod API (Events 'FunBots:*',
-- listed at the top of fun-bots' ext/Server/PluginManager.lua). fun-bots stays a generic bot mod; everything that
-- knows RealityMod or rm-commander lives here. Every module works without RealityMod; without fun-bots they idle.
--
-- Loaded:
--   SquadAI/SquadLeaderAI       the RM squad doctrine: a bot squad runs the commander's objective as a squad
--                               (gather, move in formation, take posts, care, rally, FOB; human squad leaders' markers)
--   SquadAI/CommanderAI         the AI commander of a team without a human one (RealityMod's state -> squad objectives)
--   SquadAI/Insurgency          what the squads do in an Insurgency round: search and destroy caches, guard them
--   SquadAI/StockConquest       the flags of a normal Conquest round for the AI commander while RealityMod is not running
--   Executor/CommanderExecutor  rm-commander's orders (RMCommander:*) carried out as fun-bots commands; automatic
--                               orders go to the SquadLeaderAI
--   Executor/RMSpawn            bots spawn through RealityMod while it runs, with their squad role's kit; RM weapon
--                               names for fun-bots' read-back
--   Executor/BotDebugRelay      rm-commander's bot debug view
--
-- Not loaded (docs/STATUS.md): SquadAI/legacy/ (the versions that ran inside fun-bots: vehicles, contact drill, ...
-- not ported yet), RMFunBotsServer.lua and its Core/, Adapters/, AI/, Commands/, Voice/ modules (the Aug 2026 design).

require('SquadAI/Bots')
require('SquadAI/SquadLeaderAI')
require('SquadAI/CommanderAI')
require('SquadAI/StockConquest')
require('Executor/CommanderExecutor')
require('Executor/RMSpawn')
require('Executor/BotDebugRelay')
