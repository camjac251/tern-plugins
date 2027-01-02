-- Runs where the chats are, also with no window open: has engine.ts look when something is due, and passes on what you
-- press in Up Next. Windows has no /bin/sh, so this half does nothing there.
local STEP = 2000
-- omp can run a script by itself. Installed from npm it is a Bun script, and then Bun runs this one.
local START = [[
PATH="$PATH:$HOME/.local/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin"
omp=$(command -v omp) || { echo "omp isn't installed" >&2; exit 3; }
head -c 99 "$omp" | grep -qa "^#!.*bun" && exec bun "$@"
BUN_BE_BUN=1 exec "$omp" "$@"
]]
local state = tern.getenv("XDG_STATE_HOME") or ((tern.getenv("HOME") or "") .. "/.local/state")
local DUE, PRESSED = state .. "/lookout/due", state .. "/up-next/watching/lookout/"
local working = false
local fails, rest = 0, 0 -- how often it failed in a row, and until when it rests after that

-- `press` is the file of what you pressed. It stays until that is done, or has failed three times.
local function engine(op, args, press)
	working = true
	local function over(why)
		if why then
			fails += 1
			rest = os.time() + math.min(300, 5 * 2 ^ fails)
			tern.log.warn(`{op}: {why}`)
		else
			fails = 0
		end
		if not press or (why and fails < 3) then
			working = false
			return
		end
		tern.fs.remove(press):next(function() working = false end)
	end
	local argv = { "/bin/sh", "-c", START, "sh", tern.plugin.dir .. "/engine.ts", op, args or "{}" }
	local started, run = pcall(tern.process.run, argv, { timeout_ms = 170000 })
	if not started then return over(run) end
	run:next(function(result, err) over(err or (result.status ~= 0 and `ended with {result.status}: {result.stderr}`) or nil) end)
end

local ACTS = { open = true, seen = true, ["end"] = true, drop = true }
local function step()
	tern.timer(STEP, step)
	if working or os.time() < rest then return end
	local found, files = pcall(tern.fs.list, PRESSED)
	for _, name in if found then files else {} do
		local act, id = name:match("^(%a+)%-(%d+)$")
		if ACTS[act or ""] then return engine(act, `\{"id":{id}}`, PRESSED .. name) end
		tern.fs.remove(PRESSED .. name)
	end
	local there, due = pcall(tern.fs.read, DUE)
	local at = there and tonumber(due)
	if at and at > 0 and at <= os.time() * 1000 then engine("round") end
end

if tern.fs.exists("/bin/sh") then
	engine("hook")
	step()
end
