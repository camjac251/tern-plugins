-- Runs where the chats are. history.py needs a Unix machine, so on Windows this half only says no.
local home = tern.getenv("HOME") or ""
local KEPT = { ".omp/agent/sessions", ".claude/projects", ".codex/sessions", ".gemini", ".local/share/opencode", ".pi/agent/sessions" }

tern.on("message", function()
	if not tern.fs.exists("/usr/bin/env") then return false end
	for _, folder in KEPT do
		if tern.fs.exists(home .. "/" .. folder) then return true end
	end
	return tern.getenv("PI_CODING_AGENT_DIR") ~= nil
end)

require("./page")
