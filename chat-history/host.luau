-- Runs where the chats are. history.py needs a Unix machine, so on Windows this half only says no.
-- The folders chats are kept in: the same ones as in sources.py.
local home = tern.getenv("HOME") or ""
local function from(name, folder) return tern.getenv(name) or (home .. "/" .. folder) end
local KEPT = {
	from("PI_CODING_AGENT_DIR", ".omp/agent") .. "/sessions",
	from("CLAUDE_CONFIG_DIR", ".claude") .. "/projects",
	from("CODEX_HOME", ".codex") .. "/sessions",
	from("XDG_DATA_HOME", ".local/share") .. "/opencode",
	home .. "/.gemini",
	home .. "/.pi/agent/sessions",
}

tern.on("message", function()
	if not tern.fs.exists("/usr/bin/env") then return false end
	for _, folder in KEPT do
		if tern.fs.exists(folder) then return true end
	end
	return false
end)

require("./page")
