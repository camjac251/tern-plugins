local naming = require("./names")
local asks = require("./questions")
require("./cover")
local projectFolder, key, task, spelled = naming.project, naming.key, naming.task, naming.spelled
local short, each, byRole, flat, piece = asks.short, asks.each, asks.byRole, asks.flat, asks.piece
local box, free, mark, commands = asks.box, asks.free, asks.mark, asks.commands
local question, closing, opening, lastWords, lastMessage = asks.question, asks.closing, asks.opening, asks.lastWords, asks.lastMessage

local kinds = {} -- tab → "agent", or the kind of block it shows
local crowded = {} -- projects with more than one agent tab
local agentOf = {} -- tab → its agent's folder and task, also while a file beside the agent is in front
local byRemote = false -- whether Tern groups the side tabs by git remote
local hostOf = {} -- pane → the machine it is on
local folders = {} -- machine → where its tabs are
local headed = {} -- machine → folder → whether it is a checkout whose repository then heads its tabs

local function under(map, host)
	map[host] = map[host] or {}
	return map[host]
end

-- What a tab is called, and the same with its task when its project has several agents. With `other`, an agent beside
-- the one the tab is named for: what that one is called.
local function names(tab, other)
	local agent = other or agentOf[tab.id]
	local title = if agent then agent.title else task(tab.title)
	local project = projectFolder(if agent then agent.cwd else tab.cwd, hostOf[if agent then agent.pane else tab.pane])
	local named = if not other and tab.name and tab.name ~= "" then tab.name else nil
	if not project then
		local name = named or (if title ~= "" then title else project)
		return name, name
	end
	local own = named and key(named) == key(project)
	local short = named or spelled(project, title)
	if not crowded[project] and not other then return short, short end
	local group = if own then named else spelled(project, title)
	local what = if named and not own then named else title
	return short, if what == "" or key(what) == key(group) then group else group .. ": " .. what
end

tern.chrome.tab_title(function(tab)
	local kind = kinds[tab.id] or "agent"
	-- Files, pages and other blocks already have a good title of their own.
	if kind ~= "agent" and kind ~= "terminal" then return if tab.name ~= "" then tab.name else nil end
	local agent = agentOf[tab.id]
	local host = agent and hostOf[agent.pane]
	if agent and byRemote and (headed[host] or {})[agent.cwd] and agent.title ~= "" then
		local project = projectFolder(agent.cwd, host)
		if not tab.name or tab.name == "" or (project and key(tab.name) == key(project)) then return agent.title end
		return tab.name
	end
	local _, label = names(tab)
	return label
end)

-- The to-do list under the tabs: agents that wait on you, then agents that finished while you were elsewhere.
local asked = {} -- pane → when its agent began to wait; false when that was before this plugin loaded
local finished = {} -- pane → { at, failed }, until you open the tab or check it off
local boxes = {} -- pane → the box last shown for it
local began = os.time()
local busy = {} -- pane → when its agent began to work, unless that was before this plugin loaded; false while it rests
local stuck = false -- whether Tern calls a resting chat "working"
local loaded = false
local spread = {} -- pane → true while its helpers are listed rather than one line
local told = {} -- pane → true while the row of a finished chat shows what it said
local open = tern.kv.get("open") == true -- whether the list stays open in the sidebar

-- The agents a chat started, from the cards omp shows above its composer. omp drops a card once the chat has its result,
-- failed or not, so this tells only what still works or just failed.
local trayId = {} -- pane → the id of the node that holds those cards
local since = {} -- pane → ref → when that agent began
local listed = {} -- pane → the agents shown last, in the order shown
local function helpers(cx, pane, now)
	local tray = trayId[pane] and piece(cx, pane, trayId[pane])
	if not (tray and tray.p and tray.p.role == "omp.tray") then
		trayId[pane], tray = nil, nil
		local tree = cx.session:surface(pane, { root = "dock", depth = 1, nodes = 60 })
		for _, node in ipairs(type(tree) == "table" and tree.main and tree.main.c or {}) do
			if node.p and node.p.role == "omp.tray" then
				trayId[pane] = node.id
				tray = piece(cx, pane, node.id)
			end
		end
	end
	local known, begun, found, left = since[pane] or {}, {}, {}, 0
	for _, card in ipairs(tray and tray.c or {}) do
		local p = card.p or {}
		local state = p.status
		if p.item == "agent" and p.ref and (state == "running" or state == "queued" or state == "failed") then
			local time = byRole(card, "omp.tray.time")[1]
			begun[p.ref] = known[p.ref] or now - (time and time.p.age or 0) // 1000
			if state ~= "failed" then
				left += 1
			end
			table.insert(found, { ref = p.ref, state = state, since = begun[p.ref], card = card.id })
		end
	end
	since[pane], listed[pane] = begun, found
	return found, left
end

-- Shows one of those agents in its chat's tab, as a double click on its card does. Esc there leads back.
local function visit(cx, pane, ref, now)
	cx.layout:focus(pane)
	local ok, found = pcall(helpers, cx, pane, now)
	for _, one in ipairs(ok and found or {}) do
		if one.ref == ref then
			local _, sf = piece(cx, pane, one.card, 1)
			cx.session:event(pane, { ev = "action", sf = sf, id = one.card, act = "tray.open", value = ref })
		end
	end
end

-- "CheckDocs" → "Check docs"
local function spaced(ref)
	return (ref:gsub("[-_]", " "):gsub("(%l)(%u)", "%1 %2"):gsub(" (%u)(%l)", function(a, b) return " " .. a:lower() .. b end))
end

local function age(at, now)
	if not at then return "" end
	local minutes = (now - at) // 60
	if minutes < 1 then return "now" end
	if minutes < 60 then return minutes .. "m" end
	return if minutes < 1440 then minutes // 60 .. "h" else minutes // 1440 .. "d"
end

-- Labels depend on the other tabs, so redraw them when a project gains or loses a second agent.
local function sortKinds(cx, agents, tabs)
	local found, owners, count, many = {}, {}, {}, {}
	for _, pane in cx.session:panes() do
		if pane.tab then found[pane.tab] = found[pane.tab] or pane.kind end
	end
	for _, agent in agents do
		local tab = agent.tab and tabs[agent.tab]
		if tab and not owners[tab.id] then
			found[tab.id], owners[tab.id] = "agent", { pane = agent.pane, cwd = agent.cwd, title = task(agent.title) }
			local project = projectFolder(agent.cwd, hostOf[agent.pane])
			if project then
				count[project] = (count[project] or 0) + 1
				if count[project] > 1 then many[project] = true end
			end
		end
	end
	local same = tern.json.encode({ kinds, crowded, agentOf }) == tern.json.encode({ found, many, owners })
	kinds, crowded, agentOf = found, many, owners
	if not same then tern.chrome.refresh() end
end

-- The tabs as the sidebar lists them. `tabs()` alone mixes the groups.
local function tabOrder(cx)
	local ids = {}
	for _, group in cx.session:sessions() do
		for _, tab in group.tabs do
			table.insert(ids, tab)
		end
	end
	return ids
end

-- Machines whose notices are quiet (the bell in Settings › Hosts). Their chats stay out of the count and the orange, and
-- a gray line connects and disconnects each. Tern forgets a machine it disconnects, so its name is kept here.
local known = tern.kv.get("machines") or {} -- address → name
local trying = {} -- address → "connecting" or "lost", since you pressed Connect
local hushing = false -- whether there is such a machine
local home -- the pane you were in last that is on no such machine
local UP = { connected = "on", stalled = "again", reconnecting = "again", resuming = "again" }
local function quietMachines(cx)
	local bells, on, list = cx.settings:get("quiet_hosts") or {}, {}, {}
	hushing = false
	if #bells == 0 then return on, list end
	local here = {}
	for _, host in cx.hosts:list() do
		if host.address then here[host.address] = host end
	end
	for _, address in bells do
		local host = here[address]
		local up = host and UP[host.state]
		if up then
			trying[address] = nil
			if known[address] ~= host.name then
				known[address] = host.name
				tern.kv.set("machines", known)
			end
		end
		if known[address] then
			hushing = true
			local state = up
			if not up then
				state = if trying[address] == "lost" or (host and host.state == "failed") then "lost" elseif host or trying[address] then "connecting" else "off"
			end
			local machine = { address = address, name = known[address], state = state, waiting = 0, done = 0, rows = {} }
			table.insert(list, machine)
			for _, pane in if host then host.panes else {} do
				on[pane] = machine
			end
		end
	end
	return on, list
end

-- Tern reads the name of a machine it connects from its list of saved ones, which disconnecting took it out of. A list
-- that cannot be read is left alone. Gives the writing, if there is any, to wait for.
local function save(address)
	local folder, slash = tern.plugin.dir:match("^(.*)([/\\])plugins[/\\][^/\\]+[/\\]?$")
	local path = folder .. slash .. "hosts"
	local text = tern.fs.read(path)
	for line in text:gmatch("[^\r\n]+") do
		if line:match("^%S+") == address then return nil end
	end
	if text:sub(-1) ~= "\n" then
		text ..= "\n"
	end
	return tern.fs.write(path, text .. address .. "\t" .. known[address] .. "\n")
end

local function goHome(cx)
	if home and cx.session:focused() ~= home then pcall(function() cx.layout:focus(home) end) end
end

local refresh, soon

-- omp workflows. The half of this add-on that runs where the chats run knows them (host.luau there), so each machine is
-- asked again every few seconds. A run finds its chat by the session file both know.
local BUSY, CALM = 3000, 30000 -- how often to ask, in ms
local READ = 60 -- seconds: an ended run whose chat you are looking at has been read by then
local runs, heardRuns = {}, {} -- host → its runs, ready to show; host → the same as text
local askAgain = {} -- host → when to ask next, while it has not answered
local misses = {} -- host → how often it has not answered since it connected
local EARLY = 12 -- misses: until then the half there may still be starting
local stopped, forgotten = {}, {} -- run → when you pressed Stop; run → true once seen
local lively = false -- whether there may be a run to follow
local watches = {} -- host → what add-ons there watch for your chats, and what they have to tell
local pressed = {} -- watch → what its row said when you pressed it, and when: it goes at once, and comes back if nothing came of it
local HEARD = 60 -- seconds its machine has for that

local function sentence(text) return text:sub(1, 1):upper() .. (text:sub(2):gsub("%-", " ")) end
local RANK = { quiet = 1, failed = 2, working = 3, done = 4 }

local function card(run, host)
	local over = run.state ~= "running"
	local stage = run.stages[run.stage]
	local out = {
		-- Two machines can have a run with the same id.
		id = `{host}:{run.id}`,
		run = run.id,
		order = tonumber(run.id:match("%d+$")) or 0,
		workflow = run.name,
		session = run.session,
		name = sentence(run.name),
		state = run.state,
		time = age(0, if over then run.ended else run.took),
		read = over and run.ended > READ,
		parts = {},
		marks = {},
		rows = {},
		stage = stage or "Starting",
		of = if stage and not over then `, stage {run.stage} of {#run.stages}` else "",
	}
	if over then
		out.answer = if run.state == "stopped"
			then "Stopped" .. (if stage then " in " .. stage else "")
			elseif run.state == "broke" then "It didn't finish"
			else run.answer or "Finished"
		out.label = if run.state == "broke" then "What went wrong" else run.label or "Details"
		for _, point in run.points or {} do
			table.insert(out.rows, { name = point, state = "point", time = "" })
		end
		return out
	end
	for i in run.stages do
		out.parts[i] = if i < run.stage then "past" elseif i == run.stage then "here" else "next"
	end
	table.sort(run.helpers, function(a, b)
		if a.state ~= b.state then return RANK[a.state] < RANK[b.state] end
		return a.name < b.name
	end)
	local counts = { quiet = 0, failed = 0, working = 0, done = 0 }
	for _, helper in run.helpers do
		counts[helper.state] += 1
		table.insert(out.rows, {
			name = sentence(helper.name),
			state = helper.state,
			time = if helper.state == "quiet" then "quiet " .. age(0, helper.quiet) elseif helper.state == "working" then age(0, helper.since) else helper.state,
		})
	end
	-- Only so many marks fit beside the other stages: the ones that are done give way first.
	local room = math.max(4, (160 - 14 * (#run.stages - 1)) // 12)
	for _, state in { "quiet", "failed", "working", "done" } do
		for _ = 1, math.min(counts[state], room - #out.marks) do
			table.insert(out.marks, 1, state)
		end
	end
	if counts.quiet == 1 then
		out.alert, out.alertFor = out.rows[1].name, out.rows[1].time
	elseif counts.quiet > 1 then
		out.alert, out.alertFor = counts.quiet .. " helpers", "quiet"
	end
	local later = table.concat(run.stages, ", ", run.stage + 1)
	if stage and later ~= "" then table.insert(out.rows, { name = "Then " .. later, state = "later", time = "" }) end
	out.count = if run.total == 0
		then "Starting"
		elseif run.done > 0 or counts.working < run.total then `{run.done} of {run.total} done`
		elseif run.total == 1 then "1 helper working"
		else run.total .. " helpers working"
	return out
end

-- `undo` is for what you pressed: then you hear it when the machine didn't take it.
local function tell(cx, host, op, id, act, undo)
	cx.hosts:send(host, { op = op, id = id, act = act }, { timeout_ms = 10000 }):next(function(answer, err, later)
		err = err or (type(answer) == "table" and answer.error)
		if not err then return end
		tern.log.warn(`{op}: {err}`)
		if not undo then return end
		undo()
		later:toast("error", "That didn't work", "The machine it is on didn't take it. Try again.")
		refresh(later, true)
	end)
end

local function press(cx, host, row, act, byItself)
	local id = `{host}:{row.id}`
	pressed[id] = { text = row.text, at = os.time() }
	tell(cx, host, "press", row.id, act, if byItself then nil else function() pressed[id] = nil end)
	tern.timer((HEARD + 1) * 1000, function(later)
		if later then refresh(later, true) end
	end)
end

-- News first. What belongs to the chat you are looking at has been read there.
local function watchRows(cx, files, focused)
	local out = {}
	for host, rows in watches do
		for _, row in rows do
			local id = `{host}:{row.id}`
			local was = pressed[id]
			if was and was.text == row.text and os.time() - was.at < HEARD then continue end
			pressed[id] = nil
			local pane = row.session and files[`{host}:{row.session}`]
			if row.state == "news" and not row.keep and pane and pane == focused then
				press(cx, host, row, "seen", true)
				continue
			end
			table.insert(out, {
				id = id,
				name = row.name,
				text = row.text,
				state = row.state,
				keep = row.keep,
				pane = pane and tostring(pane),
				age = if row.ago then age(0, row.ago) else "",
			})
		end
	end
	table.sort(out, function(a, b) return if (a.state == "news") == (b.state == "news") then a.id < b.id else a.state == "news" end)
	return out
end

local function watchPressed(cx, act, id)
	for host, rows in watches do
		for _, row in rows do
			if `{host}:{row.id}` ~= id then continue end
			local pane
			for _, agent in cx.agents:list() do
				if row.session and agent.omp_session_file == row.session and hostOf[agent.pane] == host then pane = agent.pane end
			end
			if act == "open" and pane then
				cx.layout:focus(pane)
				if row.keep then return end
				act = "seen"
			end
			press(cx, host, row, act)
			if act == "open" and row.state ~= "news" then pressed[id] = nil end -- only its chat opens, so its row stays
			return refresh(cx, true)
		end
	end
end

local function askRuns(cx)
	local bells, now, there = cx.settings:get("quiet_hosts") or {}, os.time(), {}
	for _, host in cx.hosts:list() do
		local id, where = host.id, {}
		for folder in folders[id] or {} do
			table.insert(where, folder)
		end
		if not (host.address and table.find(bells, host.address)) then there[id] = true end
		if host.state ~= "connected" then
			misses[id], askAgain[id] = nil, nil
		end
		if there[id] and host.state == "connected" and now >= (askAgain[id] or 0) then
			askAgain[id] = now + 20
			cx.hosts:send(id, { op = "list", folders = where }, { timeout_ms = 10000 }):next(function(answer, err, later)
				if err then
					misses[id] = (misses[id] or 0) + 1
					askAgain[id] = if misses[id] < EARLY then nil else os.time() + 60 -- a machine without the other half fails each time
					return
				end
				misses[id], askAgain[id] = nil, nil
				local changed = false
				local heads, repos = under(headed, id), under(naming.repos, id)
				for folder, one in answer.folders or {} do
					changed = changed or heads[folder] ~= one.headed or repos[folder] ~= one.name
					heads[folder], repos[folder] = one.headed, one.name
				end
				if changed then
					tern.chrome.refresh()
					soon()
				end
				local cards = {}
				for _, run in answer.runs or {} do
					local ok, one = pcall(card, run, id)
					if ok then
						-- A run that goes on keeps its name, so what you pressed for it before no longer counts.
						if one.state == "running" then
							forgotten[one.id] = nil
						else
							stopped[one.id] = nil
						end
						table.insert(cards, one)
					end
				end
				local text = tern.json.encode({ cards, answer.watched or {} })
				if text == heardRuns[id] then return end
				runs[id], heardRuns[id], watches[id] = cards, text, answer.watched
				refresh(later)
			end)
		end
	end
	for id in runs do
		if not there[id] then
			runs[id], heardRuns[id], watches[id] = nil, nil, nil
		end
	end
end

local listening = 0
local function listen(ms)
	listening += 1
	local mine = listening
	tern.timer(ms, function(cx)
		if mine ~= listening then return end
		if cx then pcall(askRuns, cx) end
		local starting = false
		for _, count in misses do
			starting = starting or count < EARLY
		end
		listen(if lively or starting then BUSY else CALM)
	end)
end

local function flowCards(cx, files, focused, now)
	local cards = {}
	for host, list in runs do
		for _, one in list do
			local pane = files[`{host}:{one.session}`]
			if not pane or forgotten[one.id] then continue end
			if one.read and pane == focused then
				forgotten[one.id] = true
				tell(cx, host, "seen", one.run)
				continue
			end
			one.pane = tostring(pane)
			one.stopping = one.state == "running" and now - (stopped[one.id] or 0) < 20
			table.insert(cards, one)
		end
	end
	table.sort(cards, function(a, b) return if a.order == b.order then a.id < b.id else a.order < b.order end)
	return cards
end

local CODING = {} -- the programs Tern itself knows as coding agents
for _, name in
	{
		"omp",
		"claude",
		"codex",
		"hermes",
		"gemini",
		"copilot",
		"cursor-agent",
		"opencode",
		"agy",
		"antigravity",
		"aider",
		"amp",
		"goose",
		"qwen",
		"crush",
		"droid",
		"auggie",
		"plandex",
	}
do
	CODING[name] = true
end

-- Tern calls any block started with a command an agent, and a paused progress bar in it a question. Only coding
-- agents belong in the list. A block without a command is a shell that a chat was started in.
local function coding(agent)
	if agent.omp_session_file or agent.model or not agent.command then return true end
	for _, program in { agent.program or "", agent.command:match("^%s*(%S+)") or "" } do
		local name = program:match("([^/\\]+)$") or ""
		if CODING[(name:lower():gsub("%.%a+$", ""))] then return true end
	end
	return false
end

local function model(cx)
	local tabs, now, agents = {}, os.time(), {}
	hostOf = {}
	for _, host in cx.hosts:list() do
		for _, pane in host.panes do
			hostOf[pane] = host.id
		end
	end
	for _, agent in cx.agents:list() do
		if coding(agent) then table.insert(agents, agent) end
	end
	-- Tern's window can go on calling a chat "working" after it restarts. A chat at work also reports progress.
	stuck = false
	for _, agent in agents do
		if agent.state ~= "working" then continue end
		if not agent.progress then
			agent.state, stuck = "idle", true
			busy[agent.pane] = false -- so that its next turn is timed from its own start
		elseif busy[agent.pane] == false then
			busy[agent.pane] = os.time()
		end
	end
	local spot = {} -- tab → its place in the sidebar
	folders = {}
	for _, tab in cx.session:tabs() do
		tabs[tab.id] = tab
		if tab.cwd and tab.cwd ~= "" and hostOf[tab.pane] then under(folders, hostOf[tab.pane])[tab.cwd] = true end
	end
	for _, agent in agents do
		if agent.cwd and agent.cwd ~= "" and hostOf[agent.pane] then under(folders, hostOf[agent.pane])[agent.cwd] = true end
	end
	for i, tab in tabOrder(cx) do
		spot[tab] = i
	end
	sortKinds(cx, agents, tabs)
	local waiting, seen, teams = {}, {}, {}
	local muted, machines = quietMachines(cx)
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
	if focused and not muted[focused] then home = focused end
	local files = {} -- machine and session file → its chat
	for _, agent in agents do
		local pane = agent.pane
		if agent.omp_session_file then files[`{hostOf[pane]}:{agent.omp_session_file}`] = pane end
		local tab = agent.tab and tabs[agent.tab]
		local title = task(agent.title)
		local owner = tab and agentOf[tab.id]
		local _, label = names(tab or agent, if owner and owner.pane ~= pane then { pane = pane, cwd = agent.cwd, title = title } else nil)
		local machine = muted[pane]
		if machine then
			if not loaded and agent.alert and agent.state == "idle" then finished[pane] = finished[pane] or {} end
			local over = finished[pane]
			local state, rank
			if agent.state == "waiting_input" then
				state, rank = "waiting", 1
			elseif agent.state == "working" then
				state, rank = "working", 3
			elseif over then
				state, rank = if over.failed then "stopped" else "done", 2
			end
			if state then
				if rank == 1 then
					machine.waiting += 1
				elseif rank == 2 then
					machine.done += 1
				end
				table.insert(machine.rows, { pane = tostring(pane), name = label, state = state, rank = rank })
			end
			continue
		end
		if agent.state == "working" then
			finished[pane] = nil
			local ok, found, left = pcall(helpers, cx, pane, now)
			if not ok or left == 0 then
				found, left = {}, 0
			end
			local team = {
				pane = tostring(pane),
				spot = agent.tab and spot[agent.tab] or 1e9,
				name = label,
				left = left,
				age = age(busy[pane], now),
				open = spread[pane] == true,
				here = agent.tab ~= nil and agent.tab == here,
				rows = {},
				more = math.max(0, #found - 20),
			}
			for i = 1, math.min(20, #found) do
				local one = found[i]
				table.insert(team.rows, {
					name = spaced(one.ref),
					state = one.state,
					age = if one.state == "running" then age(one.since, now) elseif one.state == "queued" then "waiting" else "failed",
				})
			end
			table.insert(teams, team)
		else
			since[pane] = nil
		end
		if agent.state == "waiting_input" then
			if asked[pane] == nil then asked[pane] = loaded and now end
			local b = box(cx, pane)
			boxes[pane] = b
			local row = { pane = tostring(pane), name = label, at = asked[pane] or 0, age = age(asked[pane], now), kind = "open" }
			if b then
				row.kind, row.choices, row.steps = b.kind, {}, b.steps
				row.text = if b.kind == "allow" then "Wants to use " .. b.text else short((b.text:gsub("%*%*", ""):gsub("`", "")))
				row.code = b.code and (if b.whole then b.code else short(b.code))
				row.whole, row.own, row.several = b.whole, b.own ~= nil, b.several
				row.submit, row.next, row.finish = b.submit, b.next, b.finish
				row.ask = `{b.sf}:{b.at}` -- another question gets a row of its own, also with the same words
				for _, choice in b.choices do
					table.insert(row.choices, { label = choice.label, on = choice.on })
				end
			else
				local message = lastMessage(agent)
				row.text = question(message) or opening(message) or "Waiting for your answer"
			end
			table.insert(waiting, row)
		elseif finished[pane] or (not loaded and agent.alert and agent.state ~= "working") then
			finished[pane] = finished[pane] or {}
			local item, message = finished[pane], lastMessage(agent)
			local asks = not item.failed and closing(message)
			if asks then
				table.insert(waiting, {
					pane = tostring(pane),
					name = label,
					at = item.at or 0,
					age = age(item.at, now),
					kind = "reply",
					text = asks,
					own = free(cx, pane),
				})
				continue
			end
			table.insert(seen, {
				pane = tostring(pane),
				name = label,
				at = item.at or 0,
				age = age(item.at, now),
				failed = item.failed,
				open = told[pane] == true,
				said = told[pane] and (if item.failed then "Stopped with an error.\n" else "") .. lastWords(message),
				own = told[pane] and free(cx, pane),
			})
		end
	end
	loaded = true
	table.sort(waiting, function(a, b) return if a.at == b.at then tonumber(a.pane) < tonumber(b.pane) else a.at < b.at end)
	table.sort(seen, function(a, b) return a.at > b.at end)
	local names = {}
	table.sort(teams, function(a, b)
		if a.spot ~= b.spot then return a.spot < b.spot end
		return tonumber(a.pane) < tonumber(b.pane)
	end)
	for _, team in teams do
		table.insert(names, team.name)
	end
	for pane in told do
		if not finished[pane] then told[pane] = nil end
	end
	for _, machine in machines do
		local state, name = machine.state, machine.name
		local short = if #name > 14 then name:match("^%S%S%S+") or name else name
		for _, other in machines do
			if other ~= machine and other.name:sub(1, #short) == short then short = name end
		end
		machine.act, machine.what = "Disconnect", "off"
		if state == "on" then
			machine.text = short
				.. (if machine.waiting > 0 then ", " .. machine.waiting .. " waiting" elseif machine.done > 0 then ", " .. machine.done .. " done" else "")
		elseif state == "again" then
			machine.text = short .. ", reconnecting…"
		elseif state == "connecting" then
			machine.text, machine.act = short .. ", connecting…", "Cancel"
		elseif state == "lost" then
			machine.text, machine.act, machine.what = "Can't reach " .. short, "Try again", "on"
		else
			machine.text, machine.act, machine.what = short .. ", off", "Connect", "on"
		end
		table.sort(machine.rows, function(a, b)
			if a.rank ~= b.rank then return a.rank < b.rank end
			return tonumber(a.pane) < tonumber(b.pane)
		end)
	end
	table.sort(machines, function(a, b) return a.name < b.name end)
	local cards = flowCards(cx, files, focused, now)
	-- The card of an ended workflow says what its chat would say, so that chat has no second row.
	for _, one in cards do
		for i, row in seen do
			if one.state ~= "running" and row.pane == one.pane then
				table.remove(seen, i)
				break
			end
		end
	end
	return {
		waiting = waiting,
		finished = seen,
		working = names,
		teams = teams,
		open = open,
		quiet = machines,
		flows = cards,
		watched = watchRows(cx, files, focused),
	}
end

local shown
-- Above 0 for a moment after rows changed on their own, so that a click never lands on a row that just came there.
local moving = { waiting = 0, finished = 0 }
local lastPlaces = {}
local function moved(kind, place, own)
	if place == lastPlaces[kind] then return end
	lastPlaces[kind] = place
	if own then return end
	moving[kind] += 1
	tern.timer(600, function()
		moving[kind] -= 1
	end)
end
local function failed(cx, pane, why)
	cx:toast("error", why)
	cx.layout:focus(pane)
end

-- Types an answer of your own: opens omp's field for one, fills it, and submits once omp shows exactly that text. In a
-- form with more questions it is only filled in. A form has its field in the question itself, and an older card opens a
-- dialog for it, which has to be a new one. Whenever it can't tell that this is still the same question, it sends nothing.
local sending = {}
local DIALOG = "dock/composer/dialog"
local function answer(cx, pane, b, text)
	if sending[pane] then return end
	local function stop(later)
		sending[pane] = nil
		return failed(later, pane, "Your answer was not sent. Finish it in its tab.")
	end
	local ok, before = pcall(piece, cx, pane, DIALOG, 1)
	if not b.form and (not ok or before) then return stop(cx) end
	sending[pane] = true
	if b.list then cx.session:event(pane, { ev = "activate", sf = b.sf, id = b.list, item = b.own }) end
	local tries, into = 0, nil -- `into`: the field it was typed in
	local function step(later)
		if not later then
			sending[pane] = nil
			return
		end
		tries += 1
		local still = box(later, pane)
		if still and mark(still) ~= mark(b) then return stop(later) end
		local field, submit
		local found, root = pcall(piece, later, pane, if b.form then "dock/composer/ask" else DIALOG)
		if found and root and (if b.form then still else asks.asked(root) == b.text) then
			each(root, function(n)
				if (n.k == "editor" or n.k == "input") and (not b.form or n.id:sub(1, #b.at + 1) == b.at .. "/") then field = n end
				if n.id:match("/submit$") then submit = n end
			end)
		end
		if field and not into then
			-- Something typed there before stays.
			if flat(field.p.text) ~= "" then return stop(later) end
			into = field.id
			later:run(pane, "\27[200~" .. text .. "\27[201~")
		elseif into and field and field.id ~= into then
			return stop(later)
		elseif field and submit and flat(field.p.text) == text then
			if not b.form or b.sole then later.session:event(pane, { ev = "action", sf = b.sf, id = submit.id, act = "submit" }) end
			sending[pane] = nil
			return soon()
		end
		-- A chat in another tab redraws only every second or so.
		if tries > 80 then return stop(later) end
		tern.timer(100, step)
	end
	tern.timer(100, step)
end

local cleared = {} -- the finished rows shown last, which "Clear all" clears

-- Tern stops a panel whose redraw takes over 50 ms, which a busy machine can cause, and leaves an error with a "Reload"
-- button in its place. Nothing reports that, so changing chats starts a fresh panel when this one is a few minutes old.
local FRESH, DRAFT = 300, 600 -- seconds: how long a panel is kept, and how long an unsent reply keeps it
local slot, born, switched = "todo", 0, false
local drafts = {} -- pane → when its unsent reply last changed

local function worn()
	if not switched or os.time() - born < FRESH then return false end
	for _, at in drafts do
		if os.time() - at < DRAFT then return false end
	end
	return true
end

-- Connects a muted machine or disconnects it. You stay in the chat you were in.
local turns = {} -- address → how often it was asked, so that an answer to an earlier press changes nothing
local function link(cx, what, address)
	local turn = (turns[address] or 0) + 1
	turns[address], trying[address] = turn, nil
	local function add(cx)
		if turn ~= turns[address] then return end
		local ok, answer = pcall(function() return cx.hosts:add(address) end)
		if ok then
			answer:next(function(_, err, later)
				if turn ~= turns[address] then return end
				trying[address] = if err then "lost" else nil
				-- Tern would try a machine it cannot reach again at every start.
				if err then pcall(function() later.hosts:disconnect(address) end) end
				goHome(later)
				refresh(later, true)
			end)
		else
			trying[address] = "lost"
			refresh(cx, true)
		end
	end
	if what == "on" then
		trying[address] = "connecting"
		local ok, writing = pcall(save, address)
		if ok and writing then
			writing:next(function(_, _, later) add(later) end)
		else
			add(cx)
		end
	else
		pcall(function() cx.hosts:disconnect(address) end)
		goHome(cx)
	end
	refresh(cx, true)
end

local function flow(cx, what, id)
	local host, one
	for from, list in runs do
		for _, each in list do
			if each.id == id then
				host, one = from, each
			end
		end
	end
	local pane = one and tonumber(one.pane)
	if not pane then return refresh(cx) end
	if what == "open" then
		cx.layout:focus(pane)
	elseif what == "stop" then
		stopped[id] = os.time()
		tell(cx, host, "stop", one.run, nil, function() stopped[id] = nil end)
		refresh(cx, true)
	elseif what == "seen" then
		forgotten[id], finished[pane] = true, nil
		cx.session:clear_alert(pane)
		tell(cx, host, "seen", one.run, nil, function() forgotten[id] = nil end)
		refresh(cx, true)
	elseif what == "resume" then
		-- Text you had not sent yet stays: the chat opens instead.
		local ok, sent = pcall(function() return free(cx, pane) and cx.agents:try_ask(pane, "/workflow resume " .. one.workflow).status end)
		if not ok or (sent ~= "accepted" and sent ~= "queued") then cx.layout:focus(pane) end
	end
end

local function heard(ev, cx)
	if ev.key == "draft" then
		local pane, some = ev.value:match("^(%d+) (%a+)$")
		drafts[pane] = if some == "some" then os.time() else nil
		return
	elseif ev.key == "bar" then
		open = ev.value == "open"
		tern.kv.set("open", open)
		return
	elseif ev.key == "link" then
		local what, address = ev.value:match("^(%a+) (.+)$")
		return link(cx, what, address)
	elseif ev.key == "watch" then
		local what, id = ev.value:match("^(%a+) (.+)$")
		return watchPressed(cx, what, id)
	elseif ev.key == "flow" then
		local what, id = ev.value:match("^(%a+) (.+)$")
		return flow(cx, what, id)
	elseif ev.key == "clear" then
		if moving.finished > 0 then return end
		for _, pane in cleared do
			finished[pane] = nil
			cx.session:clear_alert(pane)
		end
		return refresh(cx, true)
	end
	local action, id, index = ev.key:match("^(%a+)%-(%d+)%-?(%d*)$")
	local pane = tonumber(id)
	if not pane or (sending[pane] and action ~= "open") then return end
	if action == "open" then
		cx.layout:focus(pane)
	elseif action == "helper" then
		local one = (listed[pane] or {})[tonumber(index)]
		if one then visit(cx, pane, one.ref, os.time()) end
	elseif action == "team" then
		spread[pane] = not spread[pane]
		refresh(cx)
	elseif action == "tell" then
		told[pane] = not told[pane]
		refresh(cx)
	elseif action == "check" then
		if moving.finished > 0 then return end
		finished[pane] = nil
		cx.session:clear_alert(pane)
		refresh(cx, true)
	elseif action == "reply" then
		local text = (ev.value or ""):gsub("%c+", " "):gsub("^%s+", ""):gsub("%s+$", "")
		if text == "" then return end
		local b = boxes[pane]
		if not b then
			-- The box this was typed for may just have closed: only a finished chat takes a new message.
			if not finished[pane] then return refresh(cx) end
			if not free(cx, pane) then return failed(cx, pane, "Not sent: there is unsent text in this chat.") end
			local ok, sent = pcall(function() return cx.agents:try_ask(pane, text).status end)
			if not ok or (sent ~= "accepted" and sent ~= "queued") then
				return failed(cx, pane, if sent == "exited" then "That agent has closed." else "Not sent: this chat is busy.")
			end
			finished[pane] = nil
			cx.session:clear_alert(pane)
			return refresh(cx)
		end
		local now = box(cx, pane)
		if now and now.own and mark(now) == mark(b) then
			answer(cx, pane, now, text)
		else
			refresh(cx)
		end
	else
		-- A row that just moved under the pointer, or a box that has changed since, is not what you clicked.
		local b, now = boxes[pane], box(cx, pane, true)
		if not b or not now or mark(b) ~= mark(now) or moving.waiting > 0 then return refresh(cx) end
		local act, choice = nil, now.choices[tonumber(index)]
		if action == "pick" and choice and choice.act then
			act = choice.act
		elseif action == "pick" and choice then
			cx.session:event(pane, { ev = if now.several or now.form then "select" else "activate", sf = now.sf, id = now.list, item = choice.id })
			-- The only question of a form: the pick is the whole answer.
			if now.sole and not now.several then act = "submit" end
		elseif action == "next" and now.leads then
			cx.session:event(pane, { ev = "action", sf = now.sf, id = now.leads.id, act = now.leads.act })
		elseif action == "next" and now.next and now.choices[1] then
			cx.session:event(pane, { ev = "activate", sf = now.sf, id = now.list, item = now.choices[1].id })
		elseif action == "submit" and now.submit then
			act = "submit"
		elseif action == "deny" then
			act = "deny"
		elseif action == "allow" and now.whole then
			act = "approve"
		end
		if act and now.buttons[act] then cx.session:event(pane, { ev = "action", sf = now.sf, id = now.buttons[act], act = act }) end
		soon()
	end
end

local tick = 0
-- Moving a tab sends no event, and the working chats keep the order of your tabs.
local function follow(mine, was)
	tern.timer(1000, function(cx)
		if not cx or mine ~= tick then return end
		if table.concat(tabOrder(cx), " ") == was then
			follow(mine, was)
		else
			refresh(cx)
		end
	end)
end

function refresh(cx, own)
	local now = model(cx)
	local grouped = cx.settings:get("tab_grouping") == "Remote"
	if grouped ~= byRemote then
		byRemote = grouped
		tern.chrome.refresh()
	end
	for host, there in folders do
		for folder in there do
			if under(headed, host)[folder] == nil then
				headed[host][folder] = false
				listen(100)
			end
		end
	end
	local text = tern.json.encode(now)
	local places, live = {}, false
	for _, row in now.waiting do
		local b = row.kind ~= "reply" and boxes[tonumber(row.pane)]
		for _, part in { row.pane, row.kind, if b then mark(b) else row.text, tostring(row.own), tostring(row.submit), tostring(row.next) } do
			table.insert(places, part)
		end
		live = live or row.kind ~= "reply"
	end
	moved("waiting", table.concat(places, "\0"), own)
	cleared = {}
	for _, row in now.finished do
		table.insert(cleared, tonumber(row.pane))
		table.insert(places, row.pane)
	end
	moved("finished", table.concat(places, "\0"), own)
	if shown == nil or worn() then
		tern.ui.unmount(slot)
		slot = if slot == "todo" then "todo-next" else "todo" -- the same name would only update the old one
		tern.ui.mount(slot, { ui = "list", slot = "sidebar.panel", model = now, event = heard })
		born = os.time()
	elseif shown ~= text then
		tern.ui.update(slot, now)
	end
	shown, switched = text, false
	-- Boxes and helpers change without an event, such as when you answer part of a box in its tab. Otherwise only the
	-- ages change.
	tick += 1
	local mine = tick
	local wait = if live then 2000 elseif #now.teams > 0 or hushing or stuck then 4000 else 30000
	if #now.waiting + #now.finished + #now.working > 0 or hushing or stuck then
		tern.timer(wait, function(later)
			if later and mine == tick then refresh(later) end
		end)
	end
	if #now.teams > 1 then follow(mine, table.concat(tabOrder(cx), " ")) end
	local was = lively
	lively = #now.working > 0 or #now.flows > 0
	if lively and not was then listen(300) end
end

local pending = 0
function soon(ms)
	pending += 1
	local mine = pending
	tern.timer(ms or 300, function(cx)
		if cx and mine == pending then refresh(cx) end
	end)
end

tern.on("agent_state", function(ev)
	-- Agents already at work when this loads come without an old state, and how long they have been is not known.
	busy[ev.pane] = if ev.new == "working" and (ev.old or os.time() > began + 5) then os.time() else nil
	if ev.new == "waiting_input" then
		asked[ev.pane] = os.time()
	else
		asked[ev.pane], boxes[ev.pane], commands[ev.pane] = nil, nil, nil
	end
	if ev.new ~= "idle" then finished[ev.pane] = nil end
	soon()
end)
tern.on("agent_finished", function(ev, cx)
	-- The tab in view is already read.
	if (ev.result == "done" or ev.result == "failed") and cx.session:focused() ~= ev.pane then
		finished[ev.pane] = { at = os.time(), failed = ev.result == "failed" }
	end
	soon()
end)
tern.on("focus", function(ev)
	finished[ev.pane] = nil
	switched = true
	soon(60)
end)
tern.on("pane_closed", function(ev)
	for _, kept in { asked, finished, boxes, busy, trayId, since, listed, spread, sending, commands } do
		kept[ev.pane] = nil
	end
	soon()
end)
for _, event in { "window_start", "pane_created", "cwd", "title", "settings_changed" } do
	tern.on(event, function() soon() end)
end
soon()
listen(1000)
