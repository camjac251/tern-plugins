-- Stands in for Tern, so that the real window.luau and list.luau run with made-up chats, clocks and clicks.
local fs, luau, process = require("@lune/fs"), require("@lune/luau"), require("@lune/process")
local HERE = process.cwd:gsub("/$", "") .. "/up-next/"
local M = {}

-- window.luau only compares what it encodes, so any writing that is the same for the same value does.
local function written(value)
	if type(value) ~= "table" then return tostring(value) end
	local parts = {}
	for key, one in value do
		table.insert(parts, tostring(key) .. "=" .. written(one))
	end
	table.sort(parts)
	return "{" .. table.concat(parts, ",") .. "}"
end

function M.load(name, tern, clock)
	local loaded = {}
	local function load(file)
		if loaded[file] == nil then
			local env = { tern = tern, os = setmetatable({ time = function(t) return if t then os.time(t) else clock.now // 1000 end }, { __index = os }) }
			env.require = function(path) return load((path:gsub("^%./", ""))) end
			loaded[file] = luau.load(fs.readFile(HERE .. file .. ".luau"), { debugName = file, environment = env })() or true
		end
		return loaded[file]
	end
	return load(name)
end

-- A piece of what omp draws. Its id is its place: node("ask", {}, { node("q0", ...) }) → dock/composer/ask/q0.
function M.node(name, kind, props, children) return { name = name, k = kind, p = props or {}, c = children or {} } end
local function placed(node, above)
	local id = above .. node.name
	local out = { id = id, k = node.k, p = node.p, c = {} }
	for _, child in node.c do
		table.insert(out.c, placed(child, id .. "/"))
	end
	return out
end

-- A window with agents in panes. `world.drawn[pane]` is what its omp draws above its message field.
function M.window()
	local clock = { now = 1_800_000_000_000 }
	local world = { drawn = {}, agents = {}, hosts = { { id = 1, name = "here", state = "connected", panes = {} } }, answers = {}, focused = nil }
	local did = { events = {}, typed = {}, toasts = {}, sent = {}, asked = {} }
	local timers, on, mount = {}, {}, nil
	local function later(ms, fn)
		local timer = { at = clock.now + ms, fn = fn }
		table.insert(timers, timer)
		return { cancel = function() timer.fn = nil end }
	end
	local function soon(value, err, cx)
		return {
			next = function(_, fn)
				later(0, function() fn(value, err, cx) end)
			end,
		}
	end
	local cx = { session = {}, agents = {}, hosts = {}, settings = {}, layout = {} }
	function cx.session.surface(_, pane, opts)
		local at
		local function visit(node)
			if node.id == opts.root then at = node end
			for _, child in node.c do
				visit(child)
			end
		end
		for _, node in world.drawn[pane] or {} do
			visit(placed(node, "dock/composer/"))
		end
		return if at then { surface = { id = "s:1" }, main = at } else nil
	end
	function cx.session.event(_, pane, ev)
		table.insert(did.events, ev)
		if world.react then world.react(pane, ev) end
	end
	function cx.session.panes() return {} end
	function cx.session.tabs()
		local tabs = {}
		for _, agent in world.agents do
			table.insert(tabs, { id = agent.tab, pane = agent.pane, cwd = agent.cwd, title = agent.title, name = "" })
		end
		return tabs
	end
	function cx.session.sessions()
		local ids = {}
		for _, agent in world.agents do
			table.insert(ids, agent.tab)
		end
		return { { tabs = ids } }
	end
	function cx.session.focused() return world.focused end
	function cx.session.tab_of() return nil end
	function cx.session.clear_alert() end
	function cx.agents.list() return world.agents end
	function cx.agents.transcript(_, pane) return { { tools = { { name = "bash", status = "running", command = world.command } } } } end
	function cx.agents.try_ask(_, pane, text)
		table.insert(did.asked, text)
		return { status = "accepted" }
	end
	function cx.hosts.list() return world.hosts end
	function cx.hosts.send(_, host, message)
		table.insert(did.sent, { host = host, message = message })
		local answer = if message.op == "list" then world.answers[host] or {} else {}
		return soon(answer, world.refuse, cx)
	end
	function cx.settings.get() return nil end
	function cx.layout.focus(_, pane) world.focused = pane end
	function cx.toast(_, _, text) table.insert(did.toasts, text) end
	function cx.run(_, pane, text)
		table.insert(did.typed, text)
		if world.react then world.react(pane, { typed = text:gsub("\27%[20[01]~", "") }) end
	end
	local nothing = function() end
	local tern = {
		plugin = { dir = "/plugins/up-next" },
		json = { encode = written },
		kv = { get = nothing, set = nothing },
		log = { warn = nothing },
		css = nothing,
		command = nothing,
		chrome = { tab_title = function(fn) did.title = fn end, refresh = nothing },
		timer = function(ms, fn)
			return later(ms, function() fn(cx) end)
		end,
		on = function(name, fn) on[name] = fn end,
		ui = {
			mount = function(_, spec)
				mount, did.model = spec, spec.model
			end,
			update = function(_, model) did.model = model end,
			unmount = nothing,
		},
	}
	function world.wait(ms)
		local till = clock.now + ms
		while true do
			local first, at
			for i, timer in timers do
				if timer.at <= till and (not first or timer.at < first.at) then
					first, at = timer, i
				end
			end
			if not first then break end
			table.remove(timers, at)
			clock.now = math.max(clock.now, first.at)
			if first.fn then first.fn() end
		end
		clock.now = till
	end
	function world.press(key, value) mount.event({ key = key, ev = "click", value = value }, cx) end
	function world.tell(name, ev) on[name](ev, cx) end
	function world.agent(pane, more)
		local agent = {
			pane = pane,
			tab = pane * 10,
			cwd = "/code/recipe-site",
			title = "Chat " .. pane,
			state = "idle",
			last_message = "",
			omp_session_file = `/chats/{pane}.jsonl`,
		}
		for key, value in more or {} do
			agent[key] = value
		end
		table.insert(world.agents, agent)
		table.insert(world.hosts[more and more.host or 1].panes, pane)
		return agent
	end
	function world.start()
		M.load("window", tern, clock)
		world.wait(2000)
	end
	return world, did
end

-- The list as it is on screen: which elements there are, and what was sent when something is pressed.
function M.list()
	local there, sent, timers = {}, {}, {}
	local nothing = function() end
	local ui = setmetatable({
		el = function(key, parent) there[key] = { parent = parent, class = "", text = "" } end,
		classes = function(key, class) there[key].class = class end,
		text = function(key, text) there[key].text = text end,
		remove = function(key)
			there[key] = nil
			for child, one in table.clone(there) do
				if one.parent == key and there[child] then M.drop(there, child) end
			end
		end,
		insert = function(key, parent) there[key].parent = parent end,
		send = function(key, _, value) table.insert(sent, key .. " " .. value) end,
		after = function(_, fn)
			table.insert(timers, fn)
			return #timers
		end,
	}, { __index = function() return nothing end })
	local list = M.load("list", {}, { now = 0 })
	local model = { waiting = {}, finished = {}, working = {}, teams = {}, quiet = {}, flows = {}, watched = {}, open = false }
	return {
		there = there,
		sent = sent,
		show = function(change)
			for key, value in change do
				model[key] = value
			end
			list.update(ui, model)
		end,
		event = function(key, ev, value) list.event(ui, { key = key, ev = ev or "click", value = value or "" }) end,
		pass = function()
			local due = table.clone(timers)
			table.clear(timers)
			for _, fn in due do
				fn(ui)
			end
		end,
	}
end
function M.drop(there, key)
	there[key] = nil
	for child, one in table.clone(there) do
		if one.parent == key and there[child] then M.drop(there, child) end
	end
end

return M
