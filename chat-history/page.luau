-- The page: the chats of every coding tool on this machine, where each one was, how it ended, and Enter to go on with it.
-- history.py does the reading, searching and filtering.
local ui = tern.ui
local STEP = 150 -- rows shown, and how many more "Show more" adds
local PROJECTS = 40
local TOOLS = {
	omp = { name = "omp", icon = "app-omp" },
	claude = { name = "Claude Code", icon = "provider-anthropic" },
	codex = { name = "Codex", icon = "provider-openai-codex" },
	agy = { name = "Antigravity", icon = "provider-google-antigravity" },
	gemini = { name = "Gemini", icon = "provider-gemini" },
	opencode = { name = "OpenCode", icon = "provider-opencode" },
	pi = { name = "Pi" },
}

local function engine(op, args, done)
	local argv = { "/usr/bin/env", "python3", "-B", tern.plugin.dir .. "/history.py", op, tern.json.encode(args) }
	tern.process.run(argv, { timeout_ms = 300000 }):next(function(result, err)
		local ok, answer = pcall(tern.json.decode, if result then result.stdout else "")
		if err or not ok or type(answer) ~= "table" then
			tern.log.warn("history: " .. tostring(err or (result and result.stderr)))
			answer = { error = "Couldn't read your chats." }
		elseif result.stderr ~= "" then
			tern.log.warn("history: " .. result.stderr)
		end
		done(answer)
	end)
end

-- A project's folder as you'd write it.
local function project(folder)
	if folder == "~" then return "Home" end
	if #folder <= 3 then return folder:upper() end
	return (folder:gsub("[-_]", " "):gsub("^%l", string.upper))
end

local function age(at)
	local minutes = (os.time() - at) // 60
	if minutes < 1 then return "now" end
	if minutes < 60 then return minutes .. "m" end
	return if minutes < 1440 then minutes // 60 .. "h" else minutes // 1440 .. "d"
end

local function day(at)
	local today = os.date("*t")
	local midnight = os.time({ year = today.year, month = today.month, day = today.day, hour = 0 })
	if at >= midnight then return "Today" end
	if at >= midnight - 86400 then return "Yesterday" end
	return if at >= midnight - 7 * 86400 then "This week" else "Older"
end

local function date(at)
	local this = os.date("%Y") == os.date("%Y", at)
	return (os.date(if this then "%b %d" else "%b %d, %Y", at):gsub(" 0", " "))
end

local function thousands(count) return (tostring(count):reverse():gsub("(%d%d%d)(%d)", "%1,%2"):reverse()) end

-- "a \1hit\2 b" as spans.
local function marked(passage)
	local spans = {}
	for plain, hit in (passage .. "\1\2"):gmatch("([^\1]*)\1([^\2]*)\2") do
		if plain ~= "" then table.insert(spans, ui.span(plain, "muted")) end
		if hit ~= "" then table.insert(spans, ui.span(hit, "strong")) end
	end
	return spans
end

local function preview(s, cx)
	local id = s.on
	if not id or not s.byId[id] or s.shown[id] then return end
	s.shown[id] = {}
	engine("show", { id = id }, function(answer)
		s.shown[id] = answer
		cx:render()
	end)
end

local function wanted(s) return { query = s.query, tool = s.tool, project = s.project, limit = s.limit } end

local function take(s, cx, answer)
	s.error = answer.error
	if answer.rows then
		s.rows, s.byId, s.loading = answer.rows, {}, false
		s.matches, s.total, s.tools, s.projects = answer.matches, answer.total, answer.tools, answer.projects
		s.left, s.unread = answer.left, answer.unread
		for _, chat in s.rows do
			s.byId[chat.id] = chat
		end
		if not s.byId[s.on or ""] then
			local first = s.rows[s.on == "more" and s.asked or 1] or s.rows[1]
			s.on = first and first.id
		end
		preview(s, cx)
	end
	cx:render()
end

-- Asks for the chats that fit. Only the last question counts.
local function look(s, cx, op)
	s.turn += 1
	local mine = s.turn
	engine(op or "find", wanted(s), function(answer)
		if mine == s.turn then take(s, cx, answer) end
	end)
end

-- Reads what was said since last time, a few seconds at a time.
local function read(s, cx)
	local mine, args = s.turn, wanted(s)
	args["for"] = 3
	engine("read", args, function(answer)
		if answer.error then
			s.left = 0
			return cx:render()
		end
		s.shown = {}
		if mine == s.turn then
			take(s, cx, answer)
		else
			s.left = answer.left
		end
		if answer.left > 0 then read(s, cx) end
	end)
end

local function filter(s, cx, what, value)
	s[what], s.on, s.limit = value, nil, STEP
	if what ~= "query" then return look(s, cx) end
	-- A search waits until you stop typing.
	s.typing += 1
	local mine = s.typing
	tern.timer(120, function()
		if mine == s.typing then look(s, cx) end
	end)
end

local function resume(s, cx, id, how, stay)
	if id == "more" then
		s.asked = #s.rows + 1 -- the first chat that is new then
		s.limit += STEP
		return look(s, cx)
	end
	local chat = s.byId[id or ""]
	if not chat or s.busy then return end
	s.busy = true
	cx:render()
	engine("resume", { id = id, how = how, stay = stay }, function(answer)
		s.busy = false
		if answer.error then
			cx:toast("error", "Couldn't open " .. chat.name, answer.error)
		elseif stay then
			cx:toast("info", "Opened " .. chat.name, "It's in a new tab.")
			look(s, cx, "names")
		else
			return cx:exit(0)
		end
		cx:render()
	end)
end

local function facts(chat, shown)
	local items = {}
	local function add(k, v) table.insert(items, { k = k, v = v }) end
	add("From", if shown.from then { ui.span("omp"), ui.span(", copied from " .. TOOLS[shown.from].name, "muted") } else TOOLS[chat.tool].name)
	if shown.folder then add("Folder", if shown.gone then { ui.span(shown.folder), ui.span("  no longer there", "warning") } else shown.folder) end
	if shown.main then add("Worktree of", shown.main) end
	local was, now = shown.branch, shown.now
	if was then add("Branch", was) end
	if now and now ~= was then add("Branch now", now) end
	local first, last = date(shown.began or chat.at), date(chat.at)
	local count = if (shown.sent or 0) == 0 then "" elseif shown.sent == 1 then ", 1 message from you" else `, {thousands(shown.sent)} messages from you`
	add("When", (if first == last then last else first .. " to " .. last) .. count)
	return items
end

local function side(s)
	local chat = s.byId[s.on or ""]
	if not chat then return {} end
	local shown = s.shown[chat.id] or {}
	local top = { ui.text({ ui.span(chat.name, "strong") }) }
	if shown.id then table.insert(top, ui.node("kv", { key = "facts", items = facts(chat, shown) })) end
	if shown.recap then table.insert(top, ui.text(shown.recap)) end
	local talk = {}
	if chat.passage then table.insert(talk, ui.node("col", { key = "hit", role = "history.hit" }, { ui.text(marked(chat.passage)) })) end
	for i, turn in shown.turns or {} do
		local mine = turn.role == "user"
		table.insert(
			talk,
			ui.node("col", { key = "t" .. i, role = if mine then "history.you" else "history.agent" }, {
				if mine then ui.text(turn.text) else ui.md(turn.text, { run = false }),
			})
		)
	end
	if shown.error then table.insert(talk, ui.text({ ui.span(shown.error, "muted") })) end
	if shown.turns and #shown.turns == 0 then
		table.insert(
			talk,
			ui.text({
				ui.span(
					if shown.missed
						then "This chat couldn't be read. It is tried again later."
						elseif shown.read then "Nothing was said in this chat."
						else "Reading this chat…",
					"muted"
				),
			})
		)
	end
	return {
		ui.node("col", { key = "side-" .. chat.id, role = "history.side" }, {
			ui.node("col", { key = "top", role = "history.top" }, top),
			ui.node("scroll", { key = "talk", role = "history.talk", stick = "end", gap = "lg" }, talk),
		}),
	}
end

local function list(s)
	local items, order, group = {}, {}, nil
	for _, chat in s.rows do
		local under = chat.group or day(chat.at)
		if under ~= group then
			group = under
			table.insert(order, { group = under, label = under })
		end
		local badges = {}
		if chat.pane then table.insert(badges, { text = "open", tone = "success" }) end
		if chat.copied then table.insert(badges, { text = "copy", title = "Continued from another tool's chat" }) end
		if chat.worktree then table.insert(badges, { text = "worktree" }) end
		if chat.gone then table.insert(badges, { text = "folder gone", tone = "warning" }) end
		table.insert(order, chat.id)
		table.insert(items, {
			id = chat.id,
			label = chat.name,
			detail = if chat.path ~= "" then { ui.span(chat.path, "muted") } else nil,
			mark = { text = TOOLS[chat.tool].name, icon = TOOLS[chat.tool].icon },
			badges = badges,
			facts = { branch = chat.branch or "", age = age(chat.at) },
		})
	end
	if s.matches > #s.rows then
		table.insert(items, { id = "more", label = `Show {math.min(STEP, s.matches - #s.rows)} more` })
		table.insert(order, { group = "more", label = `{thousands(s.matches - #s.rows)} older` })
		table.insert(order, "more")
	end
	return items, order
end

local function filters(s)
	local count = 0
	for _, one in s.tools do
		count += one.count
	end
	local tabs = { { id = "from-", label = "All", count = count } }
	for _, one in s.tools do
		table.insert(tabs, { id = "from-" .. one.id, label = TOOLS[one.id].name, count = one.count })
	end
	local scopes, listed = { { id = "", label = "All projects", icon = "layers" } }, s.project == ""
	for i, one in s.projects do
		if i > PROJECTS and (listed or one.id ~= s.project) then continue end
		listed = listed or one.id == s.project
		table.insert(scopes, { id = one.id, label = project(one.id), icon = "folder", count = one.count, group = "Projects" })
	end
	return if #s.tools > 1 then tabs else nil, scopes
end

-- What is still being read, or couldn't be.
local function reading(s)
	if s.left > 0 then return `reading {thousands(s.left)} more chats` end
	if not s.unread then return nil end
	local names = {}
	for _, tool in s.unread.tools do
		table.insert(names, TOOLS[tool].name)
	end
	if #names > 0 then return `couldn't list the chats of {table.concat(names, " and ")}` end
	local chats = s.unread.chats
	return if chats > 0 then `{thousands(chats)} {if chats == 1 then "chat" else "chats"} couldn't be read` else nil
end

local function view(s)
	local items, order = list(s)
	local tabs, scopes = filters(s)
	local on = s.byId[s.on or ""]
	local can = on and (s.shown[on.id] or {}).can or { omp = true, own = true }
	local actions = { { id = "close", label = if s.query ~= "" then "Clear search" else "Close", keys = { "esc" } } }
	if on then
		local tool = TOOLS[on.tool].name
		local foreign = on.tool ~= "omp"
		table.insert(actions, { id = "stay", label = "Open in background", keys = { "shift+enter" }, ["end"] = true, disabled = on.pane ~= nil })
		if foreign and can.omp and can.own then
			table.insert(actions, { id = "own", label = if on.pane then "Go to tab" else "Open in " .. tool, keys = { "ctrl+enter" }, ["end"] = true })
		end
		table.insert(actions, {
			id = "resume",
			keys = { "enter" },
			primary = true,
			disabled = s.busy or not (can.omp or can.own),
			label = if s.busy
				then "Opening…"
				elseif on.pane and not foreign then "Go to tab"
				elseif not foreign then "Resume"
				elseif can.omp then "Continue in omp"
				else "Open in " .. tool,
		})
	end
	return {
		main = ui.col({}),
		layer = ui.col({
			ui.node("picker", {
				key = "chats",
				role = "history.page",
				size = "screen",
				layout = "cards",
				title = "Chat History",
				subtitle = reading(s),
				icon = "history",
				noun = "chats",
				placeholder = "Search names, folders, branches and what was said",
				query = s.query,
				state = if s.error and #s.rows == 0 then "error" elseif s.loading then "loading" else "ready",
				message = s.error,
				empty = if s.query ~= "" then "No chat has all of these words" else "No chats here yet",
				items = items,
				order = order,
				total = s.matches,
				selected = s.on,
				tabs = tabs,
				tab = "from-" .. s.tool,
				scopes = scopes,
				scope = s.project,
				columns = { { id = "age", format = "time" }, { id = "branch", format = "dim", priority = 50, min = 14 } },
				actions = actions,
			}, side(s)),
		}),
	}
end

local function leave(s, cx)
	if s.query ~= "" then
		filter(s, cx, "query", "")
	else
		cx:exit(0)
	end
end

-- What Enter does: omp goes on with any chat, unless it isn't there.
local function how(s, id)
	local can = (s.shown[id or ""] or {}).can
	return if can and not can.omp then "own" else "omp"
end

local STEPS = { up = -1, down = 1, page_up = -8, page_down = 8, home = -1e6, ["end"] = 1e6 }

tern.block.define("page", {
	font = "sans",
	init = function(cx)
		local s = {
			rows = {},
			byId = {},
			shown = {},
			tools = {},
			projects = {},
			matches = 0,
			total = 0,
			left = 0,
			query = "",
			tool = "",
			project = "",
			limit = STEP,
			loading = true,
			turn = 0,
			typing = 0,
		}
		-- The list shows at once from what is known, then again when everything new in the chats has been read.
		engine("find", wanted(s), function(answer)
			if answer.total == 0 then answer = {} end
			take(s, cx, answer)
			s.turn += 1
			local mine = s.turn
			engine("names", wanted(s), function(newer)
				if mine == s.turn then take(s, cx, newer) end
				s.loading = false
				read(s, cx)
			end)
		end)
		return s
	end,
	title = function() return "Chat History" end,
	view = view,
	key = function(s, key, cx)
		local step = STEPS[key.name]
		if step then
			local ids = {}
			for _, chat in s.rows do
				table.insert(ids, chat.id)
			end
			if s.matches > #s.rows then table.insert(ids, "more") end
			if #ids == 0 then return false end
			s.on = ids[math.clamp((table.find(ids, s.on) or 1) + step, 1, #ids)]
			preview(s, cx)
		elseif key.name == "tab" and #s.tools > 1 then
			local ids = { "" }
			for _, one in s.tools do
				table.insert(ids, one.id)
			end
			filter(s, cx, "tool", ids[((table.find(ids, s.tool) or 1) - 1 + (if key.shift then -1 else 1)) % #ids + 1])
		elseif key.name == "enter" then
			resume(s, cx, s.on, if key.ctrl then "own" else how(s, s.on), key.shift)
		elseif key.name == "escape" then
			leave(s, cx)
		elseif key.name == "backspace" then
			if s.query == "" then return false end
			local short = if key.ctrl or key.alt then s.query:gsub("%S+%s*$", "") else s.query:sub(1, (utf8.offset(s.query, -1) or 1) - 1)
			filter(s, cx, "query", short)
		elseif key.text and key.text ~= "" and not (key.ctrl or key.alt or key.meta) then
			filter(s, cx, "query", s.query .. key.text:gsub("%c+", " "))
		else
			return false
		end
		return true
	end,
	event = function(s, ev, cx)
		if ev.ev == "select" then
			if ev.item == "more" then return resume(s, cx, "more") end
			s.on = ev.item
			preview(s, cx)
		elseif ev.ev == "activate" then
			resume(s, cx, ev.item, how(s, ev.item))
		elseif ev.act == "tab" then
			filter(s, cx, "tool", ev.value:sub(6))
		elseif ev.act == "scope" then
			filter(s, cx, "project", ev.value)
		elseif ev.act == "resume" or ev.act == "stay" then
			resume(s, cx, s.on, how(s, s.on), ev.act == "stay")
		elseif ev.act == "own" then
			resume(s, cx, s.on, "own")
		elseif ev.act == "clear" then
			filter(s, cx, "query", "")
		elseif ev.act == "close" then
			leave(s, cx)
		end
	end,
})

return {}
