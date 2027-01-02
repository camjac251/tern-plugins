-- Runs window.luau and list.luau in a stand-in for Tern: lune run up-next/tests/run
local process = require("@lune/process")
local fake = require("./tern")
local node = fake.node
local failed, count = 0, 0
local function test(name, fn)
	count += 1
	local ok, err = pcall(fn)
	if not ok then
		failed += 1
		print(`✗ {name}\n  {tostring(err):match("^[^\n]*")}`)
	end
end
local function same(is, should, what)
	if is ~= should then error(`{what or ""} is {tostring(is)} and should be {tostring(should)}`, 2) end
end

-- omp's form, with the field at `index` open. Options are labels, or { label, off = true, on = true }.
local function form(question, options, more)
	more = more or {}
	local index = more.index or 0
	local items = {}
	for i, option in options or {} do
		local one = if type(option) == "table" then option else { option }
		table.insert(
			items,
			node("o" .. i - 1, "item", { role = "omp.ask.option", label = one[1], disabled = one.off, tone = if one.on then "accent" else nil })
		)
	end
	local inside = { node("label", "text", { role = "omp.ask.label", text = question }) }
	if options then
		if more.typing ~= nil then
			table.insert(inside, node("own", "editor", { text = more.typing }))
		else
			table.insert(items, node("other", "item", { role = "omp.ask.other", label = "Other" }))
		end
		table.insert(inside, node("f" .. index, "list", { role = "omp.ask.options" }, items))
	else
		table.insert(inside, node("own", "editor", { text = more.typing or "" }))
	end
	return node("ask", "col", { role = "omp.ask.card" }, {
		node("open", "col", { role = "omp.ask.open" }, { node("q" .. index, "col", { role = "omp.ask.field" }, inside) }),
		node("row", "row", { role = "omp.actions" }, { node("submit", "button", { actions = { click = "submit" } }) }),
	})
end

local function asking(drawn)
	local world, did = fake.window()
	world.agent(1, { state = "waiting_input" })
	world.drawn[1] = { drawn }
	world.start()
	return world, did
end
local function sentTo(did)
	local out = {}
	for _, ev in did.events do
		table.insert(out, `{ev.ev} {ev.id:match("[^/]+$")} {(ev.item or ev.act):match("[^/]+$")}`)
	end
	return table.concat(out, ", ")
end

test("a pick answers the question it was shown for", function()
	local world, did = asking(form("Which color?", { "Blue", "Green" }))
	same(did.model.waiting[1].text, "Which color?")
	world.press("pick-1-2")
	same(sentTo(did), "select f0 o1, action submit submit")
end)

test("a pick never answers the next question, also with the same words", function()
	local world, did = asking(form("Go on?", { "Yes", "No" }, { index = 0 }))
	world.drawn[1] = { form("Go on?", { "Yes", "No" }, { index = 1 }) }
	world.press("pick-1-1")
	same(sentTo(did), "")
end)

test("a choice that is off is not offered, and the others keep their place", function()
	local world, did = asking(form("Which plan?", { { "Free", on = true }, { "Team", off = true }, "Pro" }))
	same(#did.model.waiting[1].choices, 2)
	same(did.model.waiting[1].choices[2].label, "Pro")
	world.press("pick-1-2")
	same(sentTo(did), "select f0 o2, action submit submit")
end)

-- omp opens the field for an answer of your own, and shows what is typed in it.
local function typing(world, options, after)
	world.react = function(_, ev)
		if ev.ev == "activate" then world.drawn[1] = { form("Which color?", options, { typing = "" }) } end
		if ev.typed then world.drawn[1] = after or { form("Which color?", options, { typing = ev.typed }) } end
	end
end

test("an answer you type is sent once omp shows it", function()
	local world, did = asking(form("Which color?", { "Blue" }))
	typing(world, { "Blue" })
	world.press("reply-1", " 2 kinds\nof red ")
	world.wait(2000)
	same(did.typed[1], "\27[200~2 kinds of red\27[201~")
	same(sentTo(did), "activate f0 other, action submit submit")
	same(#did.toasts, 0)
end)

test("an answer you type stays here when another question came meanwhile", function()
	local world, did = asking(form("Which color?", { "Blue" }))
	world.press("reply-1", "Red")
	world.drawn[1] = { form("Delete everything?", { "Yes" }, { typing = "" }) }
	world.wait(10000)
	same(#did.typed, 0)
	same(did.toasts[1], "Your answer was not sent. Finish it in its tab.")
end)

test("an answer you type goes nowhere when its question is gone", function()
	local world, did = asking(form("Which color?", { "Blue" }))
	world.press("reply-1", "Red")
	world.drawn[1] = { node("dialog", "col", {}, { node("field", "editor", { text = "" }), node("submit", "button") }) }
	world.wait(10000)
	same(#did.typed, 0)
	same(#did.toasts, 1)
end)

test("an answer you type into an extension's card goes only into the dialog for it", function()
	for _, title in { "Name of the folder?", "Delete everything?" } do
		local card = node("ask", "col", { role = "omp.ask.card" }, {
			node("open", "col", { role = "omp.ask.open" }, {
				node("title", "text", { role = "omp.ask.question", text = "Name of the folder?" }),
				node("q0", "list", { role = "omp.ask.options" }, {
					node("o0", "item", { role = "omp.ask.option", label = "Photos" }),
					node("other", "item", { role = "omp.ask.option", label = "Type your own" }),
				}),
			}),
		})
		local world, did = asking(card)
		world.press("reply-1", "Holiday")
		world.wait(300)
		world.drawn[1] = {
			node("dialog", "col", {}, {
				node("question", "md", { role = "omp.ask.question", text = title }),
				node("field", "editor", { text = "" }),
				node("submit", "button"),
			}),
		}
		world.wait(10000)
		same(#did.typed, if title == "Name of the folder?" then 1 else 0)
	end
end)

test("what was typed is not submitted in the question after it", function()
	local world, did = asking(form("Which color?", { "Blue" }))
	typing(world, { "Blue" }, { form("Name of the folder?", nil, { typing = "Red", index = 0 }) })
	world.press("reply-1", "Red")
	world.wait(10000)
	same(sentTo(did), "activate f0 other")
	same(#did.toasts, 1)
end)

local function approval(length)
	return node("approval", "col", {}, {
		node("title", "text", { role = "omp.approval.title", text = "bash" }),
		node("shell", "shell", { role = "omp.approval.shell", presentation = { rows = { { range = { 0, length } } } } }),
		node(
			"row",
			"row",
			{ role = "omp.actions" },
			{ node("yes", "button", { actions = { click = "approve" } }), node("no", "button", { actions = { click = "deny" } }) }
		),
	})
end

test("a command is only allowed while it is the one you read", function()
	for _, now in { "rm -r build", "rm -r photo" } do
		local world, did = fake.window()
		world.command = "rm -r build"
		world.agent(1, { state = "waiting_input" })
		world.drawn[1] = { approval(#world.command) }
		world.start()
		same(did.model.waiting[1].code, "rm -r build")
		world.command = now
		world.press("allow-1")
		same(sentTo(did), if now == "rm -r build" then "action yes approve" else "")
	end
end)

test("a command too long to read here can't be allowed here", function()
	local world, did = fake.window()
	world.command = "echo " .. ("x"):rep(300)
	world.agent(1, { state = "waiting_input" })
	world.drawn[1] = { approval(#world.command) }
	world.start()
	same(did.model.waiting[1].whole, false)
	world.press("allow-1")
	same(sentTo(did), "")
end)

test("a long message in any script keeps its words", function()
	local world, did = fake.window()
	world.agent(1, { last_message = ("写好了。"):rep(600) })
	world.agent(2, { last_message = ("写好了。"):rep(600) .. "\n要发布吗？" })
	world.start()
	for pane = 1, 2 do
		world.tell("agent_finished", { pane = pane, result = "done" })
	end
	world.wait(1000)
	same(did.model.waiting[1].text, "要发布吗？")
	world.press("tell-1")
	local said = did.model.finished[1].said
	same(said:sub(1, 12), "写好了。")
	assert(utf8.len(said), "cut in the middle of a letter")
end)

test("the same numbers on two machines stay apart", function()
	local world, did = fake.window()
	world.hosts[2] = { id = 2, name = "there", state = "connected", panes = {} }
	local row = { id = "lookout/1", name = "Backup", text = "Not yet", state = "watching", session = "/chats/1.jsonl" }
	local run = function(name)
		return {
			id = name,
			name = name,
			session = "/chats/1.jsonl",
			state = "running",
			stages = { "Check" },
			stage = 1,
			helpers = {},
			done = 0,
			total = 0,
			took = 5,
		}
	end
	world.answers = { { watched = { row }, runs = { run("nightly"), run("links") } }, { watched = { row } } }
	world.agent(1)
	world.agent(2, { host = 2, omp_session_file = "/chats/1.jsonl", cwd = "/code/other" })
	world.start()
	world.wait(4000)
	same(#did.model.watched, 2)
	same(did.model.watched[2].pane, "2")
	same(#did.model.flows, 2)
	table.clear(did.sent)
	world.press("watch", "end " .. did.model.watched[2].id)
	same(did.sent[1].host, 2)
	same(did.sent[1].message.id, "lookout/1")
end)

test("a machine hears only of its own folders", function()
	local world, did = fake.window()
	world.hosts[2] = { id = 2, name = "there", state = "connected", panes = {} }
	world.agent(1)
	world.agent(2, { host = 2, cwd = "/code/secret" })
	world.start()
	world.wait(40000)
	local heard = { {}, {} }
	for _, one in did.sent do
		for _, folder in one.message.folders or {} do
			heard[one.host][folder] = true
		end
	end
	same(heard[1]["/code/secret"], nil)
	same(heard[1]["/code/recipe-site"], true)
	same(heard[2]["/code/secret"], true)
end)

test("a press its machine didn't take comes back", function()
	local world, did = fake.window()
	world.answers = { { watched = { { id = "lookout/1", name = "Backup", text = "Not yet", state = "watching" } } } }
	world.agent(1)
	world.start()
	world.wait(4000)
	world.refuse = "gone"
	world.press("watch", "end " .. did.model.watched[1].id)
	same(#did.model.watched, 0)
	world.wait(100)
	same(#did.model.watched, 1)
	same(did.toasts[1], "That didn't work")
end)

local function done(pane) return { pane = tostring(pane), name = "Chat " .. pane, at = 0, age = "now", open = true, said = "Done.", own = true } end

test("a reply you are writing stays when newer chats finish", function()
	local list = fake.list()
	list.show({ finished = { done(1) } })
	list.event("reply-1", "input", "3 things")
	same(list.sent[1], "draft 1 some")
	list.show({ finished = { done(5), done(4), done(3), done(2), done(1) } })
	assert(list.there["reply-1"], "the field is gone")
	same(list.there["dg-2"], nil)
	same(list.there.more.text, "1 more")
	list.event("send-1")
	same(list.sent[#list.sent], "reply-1 3 things")
end)

test("the next question with the same words gets a field of its own", function()
	local list = fake.list()
	local item = function(ask) return { pane = "1", name = "Chat", kind = "ask", ask = ask, text = "Name?", choices = {}, own = true, age = "" } end
	list.show({ waiting = { item("q0") } })
	list.event("reply-1", "input", "Ann")
	list.show({ waiting = { item("q1") } })
	list.event("send-1")
	same(#list.sent, 1, "sent")
end)

test("news a chat has to act on can't be ticked off, only thrown away after asking", function()
	local list = fake.list()
	list.show({ watched = { { id = "1:lookout/4", name = "Backup", text = "Broke", state = "news", keep = true, age = "1m" } } })
	same(list.there["wmark-1"].class, "mark")
	list.event("wdrop-1")
	same(#list.sent, 0, "sent")
	list.event("wdrop-1")
	same(list.sent[1], "watch drop 1:lookout/4")
end)

print(`{count - failed} of {count} tests passed`)
if failed > 0 then process.exit(1) end
