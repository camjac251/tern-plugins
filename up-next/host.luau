-- The half that runs where the chats run. It tells the sidebar which repository a folder belongs to, and which background
-- runs there are: a script can show one by keeping <id>.json in RUNS (see "Background runs" in the README). Another
-- add-on can list what it watches in WATCHING (see "Watching" there). Times go out as seconds, because the two machines'
-- clocks can differ.
local HOME = ((tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""):gsub("\\", "/"))
local RUNS = HOME .. "/.omp/agent/workflows/runs/"
local WATCHING = (tern.getenv("XDG_STATE_HOME") or HOME .. "/.local/state") .. "/up-next/watching/"
local CUT_OFF = 15 -- seconds without a sign of life
local MOST = 30 -- helpers sent for one run

local function read(id)
	local ok, run = pcall(function() return tern.json.decode(tern.fs.read(RUNS .. id .. ".json")) end)
	return if ok and type(run) == "table" then run else nil
end

local function seconds(from, to) return if from and to then math.max(0, math.floor((to - from) / 1000)) else nil end

local function summary(run, now)
	local state, ended = run.state, run.ended
	if state == "running" and now - run.at > CUT_OFF * 1000 then
		state, ended = "stopped", run.at
	end
	local stage, helpers, done, total = math.max(0, run.stage), {}, 0, 0
	for _, helper in run.helpers do
		if helper.stage == stage then
			total += 1
			if helper.state == "done" then
				done += 1
			end
			if #helpers < MOST then
				table.insert(helpers, {
					name = helper.name,
					state = helper.state,
					since = seconds(helper.since, now),
					quiet = helper.state == "quiet" and seconds(helper.last, now) or nil,
				})
			end
		end
	end
	return {
		id = run.id,
		name = run.name,
		session = run.session,
		state = state,
		took = seconds(run.started, now),
		ended = seconds(ended, now),
		stages = run.stages,
		stage = stage + 1,
		helpers = helpers,
		done = done,
		total = total,
		answer = run.answer,
		label = run.label,
		points = run.points,
	}
end

local function tidy(path) return (path:gsub("\\", "/"):gsub("%s+$", ""):gsub("/+$", "")) end

-- A path git wrote down, which may be relative to `from`.
local function resolve(path, from)
	path = tidy(path)
	if not path:match("^/") and not path:match("^%a:/") then path = from .. "/" .. path end
	local steps = 1
	while steps > 0 do
		path, steps = path:gsub("/[^/]+/%.%.%f[/\0]", "", 1)
	end
	return path
end

-- The checkout a folder is in: its repository's own folder, and the folder with the config.
local function checkout(path)
	while path ~= "" and not tern.fs.exists(path .. "/.git") do
		path = path:match("^(.*)/[^/]*$") or ""
	end
	if path == "" then return nil end
	local git = path .. "/.git"
	-- A worktree has a file there that names its own folder, which names the one with the config.
	local linked, link = pcall(tern.fs.read, git, 4096)
	if not linked then return path, git end
	local own = link:match("^gitdir:%s*(.-)%s*$")
	if not own then return nil end
	git = resolve(own, path)
	local shared, common = pcall(tern.fs.read, git .. "/commondir", 4096)
	if not shared then return path, git end
	git = resolve(common, git)
	return git:match("^(.+)/%.[^/]+$") or git:match("^(.+)%.git$") or git, git
end

-- Whether a remote's address names another machine, as Tern asks before it lists a checkout under its repository.
local function network(url)
	if url:match("^%a[%w+.-]*://") then return not url:match("^file:") end
	return url:match("^[^/:][^/:]+:[^\\]") ~= nil
end

-- Whether Tern lists a checkout's tabs under its repository's name: its origin, or else first remote, has an address.
local function headed(git)
	local found, config = pcall(tern.fs.read, git .. "/config")
	if not found then return false end
	local remote, first, origin
	for line in config:gmatch("[^\r\n]+") do
		if line:match("^%s*%[") then
			remote = line:match('^%s*%[remote "(.-)"%]')
		elseif remote then
			local url = line:match("^%s*url%s*=%s*(%S+)")
			if url then
				first = first or url
				if remote == "origin" then origin = origin or url end
			end
		end
	end
	local url = origin or first
	return url ~= nil and network(url)
end

local function belongs(folder)
	local main, git = checkout(folder)
	return {
		headed = main ~= nil and headed(git),
		-- A home folder kept in git, or one around it, is not the project of everything in it.
		name = if main and (HOME .. "/"):sub(1, #main + 1) ~= main .. "/" then main:match("([^/]+)$") else nil,
	}
end

local function watched(now)
	local rows = {}
	local ok, files = pcall(tern.fs.list, WATCHING)
	for _, file in if ok then files else {} do
		local from = file:match("^([%w%-_]+)%.json$")
		local good, found = pcall(function() return if from then tern.json.decode(tern.fs.read(WATCHING .. file)).rows else {} end)
		for _, row in if good and type(found) == "table" then found else {} do
			-- One that is not as the README says is left out, and takes no other with it.
			if type(row) ~= "table" or not row.id or type(row.name) ~= "string" or type(row.state) ~= "string" then continue end
			table.insert(rows, {
				id = `{from}/{row.id}`,
				name = row.name,
				text = tostring(row.text or ""),
				state = row.state,
				session = row.session,
				ago = seconds(tonumber(row.at), now),
				keep = row.keep,
			})
		end
	end
	return rows
end

-- Says it is done only once the file is there.
local function put(ev, path)
	tern.fs.write(path, ""):next(function(_, err) ev:reply({ error = err }) end)
end

tern.on("message", function(ev)
	local ask = ev.data
	if ask.op == "list" then
		local runs, now = {}, os.time() * 1000
		local ok, files = pcall(tern.fs.list, RUNS)
		for _, file in if ok then files else {} do
			local id = file:match("^([%w%-_]+)%.json$")
			local run = id and read(id)
			if run then
				local good, card = pcall(summary, run, now)
				if good then table.insert(runs, card) end
			end
		end
		-- A folder that is not on this machine is another one's to answer for.
		local folders = {}
		for _, folder in ask.folders or {} do
			local path = tidy(folder):gsub("^~", HOME)
			local there, exists = pcall(tern.fs.exists, path)
			local known, one = pcall(belongs, path)
			if there and exists and known then folders[folder] = one end
		end
		return { runs = runs, folders = folders, watched = watched(now) }
	end
	if ask.op == "press" then
		local from, one = tostring(ask.id):match("^([%w%-_]+)/([%w%-_]+)$")
		local act = tostring(ask.act):match("^%a+$")
		if not (from and act) then return { error = "unknown watch" } end
		return put(ev, `{WATCHING}{from}/{act}-{one}`)
	end
	local id = type(ask.id) == "string" and ask.id:match("^[%w%-_]+$")
	if not id then return { error = "unknown run" } end
	if ask.op == "stop" then return put(ev, RUNS .. id .. ".stop") end
	if ask.op == "seen" then tern.fs.remove(RUNS .. id .. ".json"):next(function(_, err) ev:reply({ error = err }) end) end
	return nil
end)
