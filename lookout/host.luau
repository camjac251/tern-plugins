-- Runs where the chats are, also with no window open: has engine.ts look when something is due, and passes on what you
-- press in Up Next. Windows has no /bin/sh, so this half does nothing there.
local STEP = 2000
-- omp can run a script by itself. Installed from npm it is a Bun script, and then Bun runs this one.
local START = [[
PATH="$PATH:$HOME/.local/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin"
omp=$(command -v omp) || exit 0
head -c 99 "$omp" | grep -qa "^#!.*bun" && exec bun "$@"
BUN_BE_BUN=1 exec "$omp" "$@"
]]
local state = tern.getenv("XDG_STATE_HOME") or ((tern.getenv("HOME") or "") .. "/.local/state")
local DUE, PRESSED = state .. "/lookout/due", state .. "/up-next/watching/lookout/"
local working = false

local function engine(op, args)
	working = true
	local argv = { "/bin/sh", "-c", START, "sh", tern.plugin.dir .. "/engine.ts", op, args or "{}" }
	tern.process.run(argv, { timeout_ms = 170000 }):next(function(result, err)
		working = false
		if err or result.stderr ~= "" then tern.log.warn(`{op}: {err or result.stderr}`) end
	end)
end

local function step()
	tern.timer(STEP, step)
	if working then return end
	local found, files = pcall(tern.fs.list, PRESSED)
	for _, name in if found then files else {} do
		pcall(tern.fs.remove, PRESSED .. name)
		local act, id = name:match("^(%a+)%-(%d+)$")
		if act == "open" or act == "seen" or act == "end" then return engine(act, `\{"id":{id}}`) end
	end
	local there, due = pcall(tern.fs.read, DUE)
	local at = there and tonumber(due)
	if at and at > 0 and at <= os.time() * 1000 then engine("round") end
end

if tern.fs.exists("/bin/sh") then
	engine("hook")
	step()
end
