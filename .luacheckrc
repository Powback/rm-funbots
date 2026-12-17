-- luacheck configuration (the same rules as fun-bots). Run it from the repository root: `luacheck ext`

std = "lua54"

-- Lowercase globals provided by VU (class, json) or defined by the mod.
read_globals = { "class", "json" }
globals = {
	"requireExists",
	string = { fields = { "split", "starts" } },
	table = { fields = { "has" } },
}

-- HACK: the first (Aug 2026) design is not loaded (ext/Server/__init__.lua) and was never run; it is checked once a
-- follow-up ports it onto fun-bots' cross-mod API. Real fix: port or delete it, then drop these lines.
exclude_files = {
	"ext/Server/RMFunBotsServer.lua", "ext/Server/RMFunBotsManager.lua",
	"ext/Server/Core/**", "ext/Server/Adapters/**", "ext/Server/AI/**", "ext/Server/Commands/**", "ext/Server/Voice/**",
	"ext/Server/SquadAI/legacy/**", "ext/Client/**", "ext/Shared/**",
}

ignore = {
	-- VU API types and libraries (Vec3, NetEvents, ...), and the mod's own classes, are capitalized
	-- globals shared across files. Locals use the p_/s_/l_/m_ prefixes, so typos in them are still caught.
	"11[123]/[A-Z].*",
	"11[123]/g_.*",

	-- Unused arguments: event callbacks and class methods keep their full signature.
	"212",
	-- Not enforced: values overwritten before use (mostly `local x = nil` before an assignment),
	-- empty branches (542) and formatting (6xx).
	"311",
	"542",
	"6",
}
