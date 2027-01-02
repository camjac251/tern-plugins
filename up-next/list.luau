-- Waiting rows keep their elements while their question stays the same, so an update never eats what you type.
local built = {} -- pane → what its row was built from
local typed = {} -- pane → the text in its reply field
local ready = false

local function el(ui, key, parent, tag, class, text)
	ui.el(key, parent, tag)
	if class then ui.classes(key, class) end
	if text then ui.text(key, text) end
end

local function button(ui, key, parent, class, text, label)
	el(ui, key, parent, "button", class, text)
	if label then ui.attr(key, "aria-label", label) end
	ui.bind(key, "click")
end

-- What every waiting row has: its mark, and its name, age and text, which open the tab.
local function row(ui, item)
	local id = item.pane
	el(ui, "row-" .. id, "waitingcard", "div", "row")
	if item.kind == "reply" then
		button(ui, "check-" .. id, "row-" .. id, "hit", nil, "Mark " .. item.name .. " as seen")
		el(ui, "mark-" .. id, "check-" .. id, "span", "mark check ask", "✓")
	else
		el(ui, "mark-" .. id, "row-" .. id, "span", "mark", "?")
		ui.attr("mark-" .. id, "aria-hidden", "true")
	end
	el(ui, "body-" .. id, "row-" .. id, "div", "body")
	button(ui, "open-" .. id, "body-" .. id, "to")
	el(ui, "top-" .. id, "open-" .. id, "span", "top")
	el(ui, "name-" .. id, "top-" .. id, "span", "name")
	el(ui, "age-" .. id, "top-" .. id, "span", "age")
	el(ui, "text-" .. id, "open-" .. id, "span", "text")
end

local function field(ui, item, parent, hint)
	local id = item.pane
	el(ui, "field-" .. id, parent, "div", "field")
	el(ui, "reply-" .. id, "field-" .. id, "input", "reply")
	ui.attr("reply-" .. id, "placeholder", hint)
	ui.attr("reply-" .. id, "aria-label", "Reply to " .. item.name)
	for _, name in { "input", "keydown", "focus", "blur" } do
		ui.bind("reply-" .. id, name)
	end
	button(ui, "send-" .. id, "field-" .. id, "send", "↑", "Send")
end

local function answers(ui, item)
	local id, body = item.pane, "body-" .. item.pane
	if item.code and item.code ~= "" then el(ui, "code-" .. id, body, "div", "code", item.code) end
	if item.kind == "allow" then
		el(ui, "acts-" .. id, body, "div", "acts")
		if item.whole then
			button(ui, "allow-" .. id, "acts-" .. id, "act yes", "Allow")
		else
			button(ui, "open-" .. id .. "-1", "acts-" .. id, "act yes", "Open to read it all")
		end
		button(ui, "deny-" .. id, "acts-" .. id, "act", "Deny")
	end
	if item.choices and #item.choices > 0 then
		el(ui, "opts-" .. id, body, "div", "opts")
		for i, choice in item.choices do
			button(ui, "pick-" .. id .. "-" .. i, "opts-" .. id, "opt", choice.label)
		end
	end
	if item.own then field(ui, item, body, if item.kind == "reply" then "Reply" elseif #item.choices == 0 then "Type an answer" else "Or type an answer") end
	if item.submit then
		button(ui, "submit-" .. id, body, "act yes submit", "Submit")
	elseif item.next then
		button(ui, "next-" .. id, body, "act yes submit", "Next")
	elseif item.finish then
		button(ui, "open-" .. id .. "-1", body, "act yes submit", "Open to finish")
	end
end

local function shape(item)
	local parts = {
		item.kind,
		item.ask or "",
		item.text,
		item.code or "",
		tostring(item.whole),
		tostring(item.own),
		tostring(item.submit),
		tostring(item.next),
		tostring(item.finish),
	}
	for _, choice in item.choices or {} do
		table.insert(parts, choice.label)
	end
	return table.concat(parts, "\0")
end

-- The rows of the lists that keep theirs, as they are on screen: a new one lands at the end. Putting them in order
-- moves them, which keeps what they hold, such as what you type.
local laid = { waitingcard = {}, teams = {}, donerows = {} }
local function added(parent, key) table.insert(laid[parent], key) end
local function drop(ui, parent, key)
	ui.remove(key)
	local at = table.find(laid[parent], key)
	if at then table.remove(laid[parent], at) end
end

local function arrange(ui, parent, want)
	if table.concat(laid[parent], " ") == table.concat(want, " ") then return end
	for i = #want, 1, -1 do
		ui.insert(want[i], parent, want[i + 1])
	end
	laid[parent] = want
end

-- Under the working line: each working chat, its helpers as dots or spread into a list.
local DOTS = 5
local rows = {} -- the working chats shown last
local went, left = nil, nil -- the chat just clicked, marked as the current one before its tab has come up, and the one before
local function current()
	for _, team in rows do
		if team.here then return team.pane end
	end
	return nil
end

local function mark(ui)
	local here = went or current()
	for _, team in rows do
		ui.classes("tr-" .. team.pane, if team.pane == here then "team here" else "team")
	end
end

local clicks = 0
local function go(ui, pane)
	went, left = pane, current()
	clicks += 1
	local mine = clicks
	mark(ui)
	ui.after(1200, function(later)
		if mine ~= clicks then return end
		went = nil
		mark(later)
	end)
end

local drawn = {} -- pane → what the parts of its line were built from
local function line(ui, team)
	local id, many = team.pane, #team.rows > 0
	local open = team.open and many
	local was = drawn[id]
	if was and was.many ~= many then
		drop(ui, "teams", "tg-" .. id)
		was = nil
	end
	if not was then
		was = { many = many, dots = "", kids = "" }
		drawn[id] = was
		el(ui, "tg-" .. id, "teams", "div", "group")
		added("teams", "tg-" .. id)
		-- As in a file tree: the arrow folds, a name takes you there.
		el(ui, "tr-" .. id, "tg-" .. id, "div", "team")
		if many then
			button(ui, "team-" .. id, "tr-" .. id, "arrow", "›")
		else
			el(ui, "team-" .. id, "tr-" .. id, "span", "arrow")
		end
		button(ui, "open-" .. id .. "-2", "tr-" .. id, "pick")
		el(ui, "tn-" .. id, "open-" .. id .. "-2", "span", "name")
		el(ui, "td-" .. id, "open-" .. id .. "-2", "span", "age")
	end
	if many then
		ui.classes("team-" .. id, if open then "arrow down" else "arrow")
		ui.attr("team-" .. id, "aria-label", (if open then "Hide" else "List") .. " the helpers of " .. team.name)
		ui.attr("team-" .. id, "aria-expanded", tostring(open))
	end
	local dots, kids = {}, {}
	for i, one in team.rows do
		if open then
			table.insert(kids, one.state .. one.name)
		elseif i <= DOTS then
			table.insert(dots, one.state)
		end
	end
	if open and team.more > 0 then table.insert(kids, "more") end
	local want = table.concat(dots, " ")
	if want ~= was.dots then
		if was.dots ~= "" then ui.remove("ts-" .. id) end
		was.dots = want
		if want ~= "" then
			el(ui, "ts-" .. id, "open-" .. id .. "-2", "span", "dots")
			ui.insert("ts-" .. id, "open-" .. id .. "-2", "td-" .. id)
			for i, state in dots do
				el(ui, "ts-" .. id .. "-" .. i, "ts-" .. id, "span", "st " .. state)
			end
		end
	end
	want = table.concat(kids, "\0")
	if want ~= was.kids then
		if was.kids ~= "" then ui.remove("kids-" .. id) end
		was.kids = want
		if want ~= "" then
			el(ui, "kids-" .. id, "tg-" .. id, "div", "kids")
			for i, one in team.rows do
				local kid = id .. "-" .. i
				button(ui, "helper-" .. kid, "kids-" .. id, "kid " .. one.state)
				el(ui, "ks-" .. kid, "helper-" .. kid, "span", "st " .. one.state)
				el(ui, "kn-" .. kid, "helper-" .. kid, "span", "names", one.name)
				el(ui, "ka-" .. kid, "helper-" .. kid, "span", "age")
			end
			if team.more > 0 then el(ui, "km-" .. id, "kids-" .. id, "span", "kid more") end
		end
	end
	ui.text("tn-" .. id, team.name)
	ui.text("td-" .. id, if team.left > 0 then team.left .. " left" else team.age)
	if open then
		for i, one in team.rows do
			ui.text("ka-" .. id .. "-" .. i, one.age)
		end
		if team.more > 0 then ui.text("km-" .. id, "and " .. team.more .. " more") end
	end
end

local function teams(ui, model)
	local want, still = {}, {}
	for _, team in model.teams do
		still[team.pane] = true
		table.insert(want, "tg-" .. team.pane)
	end
	for pane in drawn do
		if not still[pane] then
			drop(ui, "teams", "tg-" .. pane)
			drawn[pane] = nil
		end
	end
	for _, team in model.teams do
		line(ui, team)
	end
	arrange(ui, "teams", want)
	rows = model.teams
	if went and current() ~= left then went = nil end
	mark(ui)
end

-- A press on the line keeps the panel open in the sidebar, above the finished chats, until the next press. Otherwise it
-- floats over the tabs while the pointer rests on the line or on the panel, or while you type in it.
local last = nil -- the model shown last
local open = false
local raised = false
local over = { bar = false, up = false, foot = false } -- where the pointer is
local writing = nil -- the waiting pane whose reply field has the keyboard
local soon = nil -- the timer about to show or hide it
local function raise(ui, on)
	if soon then ui.cancel(soon) end
	soon = nil
	if on == raised then return end
	raised = on
	if on then
		ui.layer("up", "popover", { trap = "none" })
		ui.anchor("up", "foot", { side = "above", gap = 6 })
	else
		ui.layer("up", "hidden")
	end
end

local function settle(ui)
	if soon then ui.cancel(soon) end
	soon = ui.after(if raised then 260 else 180, function(later)
		soon = nil
		-- The finished chats lie between the line and the panel, so crossing them keeps it up.
		raise(later, not open and (over.bar or over.up or (raised and over.foot) or writing ~= nil))
	end)
end

local function close(ui)
	over.bar, over.up, over.foot, writing = false, false, false, nil
	raise(ui, false)
end

-- The finished chats, newest first. The arrow of one shows what it said last, with a field to answer it.
local SHOWN = 3
local all = false -- whether the older ones show too
local doneRows = {} -- pane → whether its row, and what it said, are built
local function done(ui)
	local finished = last.finished
	if #finished <= SHOWN then all = false end
	-- One you are writing a reply in stays, also when newer ones push it down.
	local shown, want, still = {}, {}, {}
	for i, item in finished do
		if i <= SHOWN or open or all or (typed[item.pane] or "") ~= "" then
			table.insert(shown, item)
			table.insert(want, "dg-" .. item.pane)
			still[item.pane] = true
		end
	end
	local many = #shown
	for pane in doneRows do
		if not still[pane] then
			drop(ui, "donerows", "dg-" .. pane)
			doneRows[pane], typed[pane] = nil, nil
		end
	end
	for _, item in shown do
		local id, group = item.pane, "dg-" .. item.pane
		if not doneRows[id] then
			el(ui, group, "donerows", "div")
			added("donerows", group)
			el(ui, "done-" .. id, group, "div")
			button(ui, "check-" .. id, "done-" .. id, "hit", nil, "Mark " .. item.name .. " as seen")
			el(ui, "mark-" .. id, "check-" .. id, "span", "mark check", "✓")
			button(ui, "open-" .. id, "done-" .. id, "to")
			el(ui, "name-" .. id, "open-" .. id, "span", "name")
			el(ui, "age-" .. id, "open-" .. id, "span", "age")
			button(ui, "tell-" .. id, "done-" .. id, "arrow", "›", "What " .. item.name .. " said")
			doneRows[id] = { said = false, own = false }
		end
		local built = doneRows[id]
		if built.said ~= item.open then
			built.said = item.open
			if item.open then
				el(ui, "said-" .. id, group, "div", "said")
			else
				ui.remove("said-" .. id)
			end
		end
		-- What you have typed stays, even once there is unsent text in the chat itself.
		local own = item.open and (item.own or (built.own and (typed[id] or "") ~= ""))
		if built.own ~= own then
			built.own = own
			if own then
				field(ui, item, group, "Reply")
			else
				ui.remove("field-" .. id)
				typed[id] = nil
			end
		end
		if item.open then ui.text("said-" .. id, item.said) end
		ui.classes(group, if item.open then "donegroup spread" else "donegroup")
		ui.classes("done-" .. id, if item.failed then "donerow failed" else "donerow")
		ui.classes("tell-" .. id, if item.open then "arrow down" else "arrow")
		ui.attr("tell-" .. id, "aria-expanded", tostring(item.open))
		ui.text("name-" .. id, item.name)
		ui.text("age-" .. id, if item.failed then "stopped" else item.age)
	end
	arrange(ui, "donerows", want)
	ui.classes("done", if many == 0 then "done none" else "done")
	ui.classes("donefoot", if #finished > SHOWN or (open and #finished > 1) then "donefoot" else "donefoot none")
	ui.classes("more", if open then "more none" else "more")
	ui.text("more", if all then "Show less" else #finished - many .. " more")
end

-- The machines muted with their bell in Settings › Hosts: a gray line for each, which opens to its chats, and its button
-- connects or disconnects it. They change nothing else here.
local peek = nil -- the address of the machine whose chats show
local pressed = false
local shownMachines = {}
local calmly = nil -- what the lines were built from
local function calm(ui)
	shownMachines = last.quiet
	local parts, still = {}, false
	for _, machine in shownMachines do
		local on = peek == machine.address and #machine.rows > 0
		still = still or on
		for _, part in { machine.address, machine.text, machine.act, tostring(on), tostring(#machine.rows > 0) } do
			table.insert(parts, part)
		end
		for _, one in if on then machine.rows else {} do
			for _, part in { one.pane, one.name, one.state } do
				table.insert(parts, part)
			end
		end
	end
	if not still then peek = nil end
	local now = table.concat(parts, "\0")
	if now == calmly then return end
	if calmly then ui.remove("calms") end
	calmly = now
	el(ui, "calms", "calm", "div")
	ui.classes("calm", if #shownMachines == 0 then "calm none" else "calm")
	for i, machine in shownMachines do
		local on = peek == machine.address
		-- Above the line, so that a second press closes them instead of opening the last one.
		for _, one in if on then machine.rows else {} do
			button(ui, "calm-" .. one.pane, "calms", "calmline in")
			el(ui, "calmname-" .. one.pane, "calm-" .. one.pane, "span", "names", one.name)
			el(ui, "calmstate-" .. one.pane, "calm-" .. one.pane, "span", "age", one.state)
		end
		el(ui, "calmrow-" .. i, "calms", "div", "calmrow")
		button(ui, "machine-" .. i, "calmrow-" .. i, if #machine.rows > 0 then "calmline" else "calmline still")
		ui.attr("machine-" .. i, "aria-expanded", tostring(on))
		el(ui, "who-" .. i, "machine-" .. i, "span", "names", machine.text)
		button(ui, "link-" .. i, "calmrow-" .. i, "link", machine.act, machine.act .. " " .. machine.name)
	end
end

-- What other add-ons watch for your chats: one line that unfolds, and a row of its own for each that has news.
local watched = { rows = {}, news = {} }
local unfoldedWatches = false
local sure = nil -- the watch whose Stop or Drop was pressed once
local watchedFrom = nil -- what the rows were built from
-- A button for what nothing brings back, which asks once more.
local function twice(ui, key, parent, one, text, label)
	button(ui, key, parent, if sure == one.id then "link sure" else "link", if sure == one.id then "Sure?" else text, label .. one.name)
end

local function watching(ui)
	watched = { rows = {}, news = {} }
	local parts = { tostring(unfoldedWatches), tostring(sure) }
	for _, one in last.watched do
		table.insert(if one.state == "news" then watched.news else watched.rows, one)
		for _, part in { one.id, one.name, one.text, one.state, one.age, tostring(one.keep) } do
			table.insert(parts, part)
		end
	end
	local now = table.concat(parts, "\0")
	if now == watchedFrom then return end
	if watchedFrom then
		ui.remove("wnews")
		ui.remove("wrows")
	end
	watchedFrom = now
	el(ui, "wnews", "watchnews", "div")
	for i, one in watched.news do
		el(ui, "wgroup-" .. i, "wnews", "div", "donegroup")
		el(ui, "wrow-" .. i, "wgroup-" .. i, "div", "donerow")
		if one.keep then
			-- Its chat still has to act on it, so there is nothing to tick off.
			el(ui, "wseen-" .. i, "wrow-" .. i, "span", "hit")
			el(ui, "wmark-" .. i, "wseen-" .. i, "span", "mark", "!")
			ui.attr("wmark-" .. i, "aria-hidden", "true")
		else
			button(ui, "wseen-" .. i, "wrow-" .. i, "hit", nil, "Mark " .. one.name .. " as seen")
			el(ui, "wmark-" .. i, "wseen-" .. i, "span", "mark check ask", "✓")
		end
		button(ui, "wnew-" .. i, "wrow-" .. i, "to tall")
		el(ui, "wntop-" .. i, "wnew-" .. i, "span", "top")
		el(ui, "wnname-" .. i, "wntop-" .. i, "span", "name", one.name)
		el(ui, "wnage-" .. i, "wntop-" .. i, "span", "age", one.age)
		el(ui, "wntext-" .. i, "wnew-" .. i, "span", "text", one.text)
		if one.keep then twice(ui, "wdrop-" .. i, "wrow-" .. i, one, "Drop", "Throw away the news of ") end
	end
	local count = #watched.rows
	ui.classes("watchnews", if #watched.news == 0 then "none" else "done")
	ui.classes("watching", if count == 0 then "none" else "working")
	ui.text("wcount", count .. " watched")
	ui.attr("whead", "aria-expanded", tostring(unfoldedWatches))
	ui.classes("warrow", if unfoldedWatches then "arrow down" else "arrow")
	el(ui, "wrows", "watching", "div")
	for i, one in if unfoldedWatches then watched.rows else {} do
		el(ui, "wline-" .. i, "wrows", "div", if one.state == "trouble" then "watch trouble" else "watch")
		button(ui, "wopen-" .. i, "wline-" .. i, "to tall")
		el(ui, "wname-" .. i, "wopen-" .. i, "span", "name", one.name)
		el(ui, "wtext-" .. i, "wopen-" .. i, "span", "text", one.text)
		twice(ui, "wend-" .. i, "wline-" .. i, one, "Stop", "Stop watching ")
	end
end

-- omp workflows, a card each: a click opens its chat, the arrow unfolds its helpers or its answer, and its button stops
-- it or goes on where it stopped.
local shownFlows = {}
local cards = {} -- place → what the card there was built for
local unfolded = {} -- run → whether its list shows
local filled = {} -- place → what its marks and its list were built from
local MARKED = { quiet = true, failed = true, working = true, done = true }
local function flowRows(ui, i, flow)
	local parts = { tostring(unfolded[flow.id]), table.concat(flow.parts, " "), table.concat(flow.marks, " ") }
	for _, one in flow.rows do
		table.insert(parts, one.name .. "\1" .. one.state .. "\1" .. one.time)
	end
	local now = table.concat(parts, "\0")
	if filled[i] == now then return end
	if filled[i] then
		ui.remove("fltrack-" .. i)
		ui.remove("flrows-" .. i)
	end
	filled[i] = now
	el(ui, "fltrack-" .. i, "flopen-" .. i, "span", "fl-track")
	ui.attr("fltrack-" .. i, "aria-hidden", "true")
	for k, part in flow.parts do
		if part == "here" and #flow.marks > 0 then
			el(ui, "flhelp-" .. i, "fltrack-" .. i, "span", "fl-help")
			for m, state in flow.marks do
				el(ui, `flmark-{i}-{m}`, "flhelp-" .. i, "span", "fl-m is-" .. state)
			end
		else
			el(ui, `flpart-{i}-{k}`, "fltrack-" .. i, "span", "fl-part is-" .. part)
		end
	end
	el(ui, "flrows-" .. i, "flfold-" .. i, "div")
	for k, one in if unfolded[flow.id] then flow.rows else {} do
		local key = `flrow-{i}-{k}`
		el(ui, key, "flrows-" .. i, "div", "fl-row is-" .. one.state)
		el(ui, "gut" .. key, key, "span", "fl-gut", if one.state == "point" then tostring(k) else nil)
		if MARKED[one.state] then el(ui, "m" .. key, "gut" .. key, "span", "fl-m is-" .. one.state) end
		el(ui, "who" .. key, key, "span", "fl-who", one.name)
		if one.time ~= "" then el(ui, "time" .. key, key, "span", "fl-time", one.time) end
	end
end

local function flows(ui)
	shownFlows = last.flows
	ui.classes("flows", if #shownFlows == 0 then "none" else "fl-all")
	for i = 1, math.max(#cards, #shownFlows) do
		local flow = shownFlows[i]
		local over = flow and flow.state ~= "running"
		local was = flow and flow.id .. tostring(over)
		if cards[i] and cards[i] ~= was then ui.remove("fl-" .. i) end
		if not flow then
			cards[i], filled[i] = nil, nil
			continue
		end
		if cards[i] ~= was then
			cards[i], filled[i] = was, nil
			el(ui, "fl-" .. i, "flows", "div")
			if over then
				button(ui, "flseen-" .. i, "fl-" .. i, "fl-seen", nil, "Mark " .. flow.name .. " as seen")
				el(ui, "flring-" .. i, "flseen-" .. i, "span", "fl-ring", "✓")
			else
				el(ui, "flalert-" .. i, "fl-" .. i, "div")
				el(ui, "flsign-" .. i, "flalert-" .. i, "span", "fl-gut")
				el(ui, "fltri-" .. i, "flsign-" .. i, "span", "fl-tri")
				el(ui, "flwho-" .. i, "flalert-" .. i, "span", "fl-who")
				el(ui, "flfor-" .. i, "flalert-" .. i, "span", "fl-for")
			end
			button(ui, "flopen-" .. i, "fl-" .. i, "fl-open")
			el(ui, "flline-" .. i, "flopen-" .. i, "span", "fl-line")
			el(ui, "flgut-" .. i, "flline-" .. i, "span", "fl-gut")
			if not over then el(ui, "fldot-" .. i, "flgut-" .. i, "span", "fl-m is-working") end
			el(ui, "flname-" .. i, "flline-" .. i, "span", if over then "fl-answer" else "fl-name")
			el(ui, "flwhere-" .. i, "flopen-" .. i, "span", "fl-where")
			el(ui, "flhere-" .. i, "flwhere-" .. i, "span", "fl-here")
			el(ui, "flof-" .. i, "flwhere-" .. i, "span", "fl-of")
			el(ui, "fltime-" .. i, if over then "flwhere-" .. i else "flline-" .. i, "span", "fl-time")
			el(ui, "flfold-" .. i, "fl-" .. i, "div")
			el(ui, "flfoot-" .. i, "fl-" .. i, "div", "fl-foot")
			button(ui, "flmore-" .. i, "flfoot-" .. i)
			el(ui, "flarrow-" .. i, "flmore-" .. i, "span", "fl-arrow", "›")
			ui.attr("flarrow-" .. i, "aria-hidden", "true")
			el(ui, "flcount-" .. i, "flmore-" .. i, "span", "fl-who")
			button(ui, "flact-" .. i, "flfoot-" .. i)
		end
		local stopped, on = flow.state == "stopped", unfolded[flow.id] == true and #flow.rows > 0
		ui.classes("fl-" .. i, "fl is-" .. flow.state .. (if over then " over" else "") .. (if flow.alert then " alarm" else ""))
		if not over then
			ui.classes("flalert-" .. i, if flow.alert then "fl-alert" else "none")
			ui.text("flwho-" .. i, flow.alert or "")
			ui.text("flfor-" .. i, flow.alertFor or "")
		end
		ui.text("flname-" .. i, if over then flow.answer else flow.name)
		ui.text("fltime-" .. i, flow.time)
		ui.text("flhere-" .. i, if over then flow.name else flow.stage)
		ui.text("flof-" .. i, flow.of)
		ui.text("flcount-" .. i, if over then flow.label else flow.count)
		ui.classes("flmore-" .. i, if over and #flow.rows == 0 then "none" else "fl-more")
		ui.attr("flmore-" .. i, "aria-expanded", tostring(on))
		ui.classes("flarrow-" .. i, if on then "fl-arrow down" else "fl-arrow")
		local act = if stopped then "Resume" elseif flow.stopping then "Stopping…" elseif not over then "Stop" else ""
		ui.text("flact-" .. i, act)
		ui.attr("flact-" .. i, "aria-label", act .. " " .. flow.name)
		ui.classes("flact-" .. i, if act == "" then "none" elseif flow.stopping then "fl-act still" else "fl-act")
		ui.classes("flfoot-" .. i, if act == "" and #flow.rows == 0 then "none" else "fl-foot")
		ui.classes("flfold-" .. i, if on then "fl-fold" else "none")
		flowRows(ui, i, flow)
	end
end

local function summary(ui)
	local waiting, working, count = #last.waiting, #last.working, #watched.rows
	local empty = waiting + working + count == 0
	local what, rest = "", ""
	if open then
		what = "Show less"
	elseif waiting == 1 then
		what, rest = last.waiting[1].name, "needs you"
	elseif waiting > 1 then
		what = waiting .. " need you"
	elseif working > 0 then
		what = working .. " working"
	else
		what = count .. " watched"
	end
	ui.text("what", what)
	ui.text("rest", rest)
	ui.classes("bar", if empty then "bar none" elseif open then "bar less" elseif waiting > 0 then "bar ask" elseif working == 0 then "bar idle" else "bar")
	ui.attr("bar", "aria-expanded", tostring(open))
	ui.classes("root", if empty then "todo none" else "todo")
	local kept = open and not empty
	ui.classes("stay", if kept then "stay" else "stay none")
	ui.classes("foot", if kept then "kept" else "")
	if empty then close(ui) end
end

local function update(ui, model)
	last = model
	if not ready then
		ready = true
		open = model.open
		el(ui, "stay", "", "div")
		el(ui, "foot", "", "div")
		el(ui, "watchnews", "foot", "div")
		el(ui, "done", "foot", "div")
		el(ui, "donerows", "done", "div", "donerows")
		el(ui, "donefoot", "done", "div")
		button(ui, "more", "donefoot")
		button(ui, "clear", "donefoot", "clear", "Clear all")
		el(ui, "calm", "foot", "div")
		el(ui, "flows", "foot", "div")
		button(ui, "bar", "foot")
		el(ui, "bardot", "bar", "span", "dot")
		el(ui, "what", "bar", "span", "what")
		el(ui, "rest", "bar", "span", "rest")
		el(ui, "tick", "bar", "span", "tick", "›")
		ui.attr("tick", "aria-hidden", "true")
		el(ui, "up", "", "div", "up")
		ui.layer("up", "hidden")
		for key in over do
			ui.bind(key, "pointerenter")
			ui.bind(key, "pointerleave")
		end
		ui.bind("up", "dismiss")
		el(ui, "root", if open then "stay" else "up", "div")
		el(ui, "waiting", "root", "section")
		el(ui, "waitinghead", "waiting", "div", "head")
		el(ui, "waitingtitle", "waitinghead", "span", nil, "Needs you")
		el(ui, "waitingcount", "waitinghead", "span")
		el(ui, "waitingcard", "waiting", "div", "card")
		el(ui, "working", "root", "section")
		el(ui, "workinghead", "working", "div", "line")
		el(ui, "dot", "workinghead", "span", "dot")
		el(ui, "many", "workinghead", "span")
		el(ui, "teams", "working", "div", "teams")
		el(ui, "watching", "root", "section")
		button(ui, "whead", "watching", "whead")
		el(ui, "warrow", "whead", "span", "arrow", "›")
		ui.attr("warrow", "aria-hidden", "true")
		el(ui, "wcount", "whead", "span")
	end
	-- A chat has a row in one list at a time, so both lists let go of theirs before either adds one.
	local here = {}
	for _, item in model.waiting do
		here[item.pane] = shape(item)
	end
	for pane, was in built do
		if here[pane] ~= was then
			drop(ui, "waitingcard", "row-" .. pane)
			built[pane], typed[pane] = nil, nil
			if writing == pane then
				writing = nil
				settle(ui)
			end
		end
	end
	done(ui)
	local waitingRows = {}
	for _, item in model.waiting do
		if not built[item.pane] then
			row(ui, item)
			added("waitingcard", "row-" .. item.pane)
			answers(ui, item)
			built[item.pane] = here[item.pane]
		end
		for i, choice in item.choices or {} do
			ui.classes("pick-" .. item.pane .. "-" .. i, if choice.on then "opt on" else "opt")
			if item.several then ui.attr("pick-" .. item.pane .. "-" .. i, "aria-pressed", tostring(choice.on)) end
		end
		ui.text("name-" .. item.pane, item.name)
		ui.text("age-" .. item.pane, if item.steps then item.steps else item.age)
		ui.text("text-" .. item.pane, item.text)
		table.insert(waitingRows, "row-" .. item.pane)
	end
	arrange(ui, "waitingcard", waitingRows)
	ui.classes("waiting", if #model.waiting == 0 then "waiting none" else "waiting")
	ui.text("waitingcount", tostring(#model.waiting))
	ui.classes("working", if #model.working == 0 then "working none" else "working")
	ui.text("many", #model.working .. " working")
	teams(ui, model)
	calm(ui)
	watching(ui)
	flows(ui)
	summary(ui)
end

local function event(ui, ev)
	local kind, pane = ev.key:match("^(%a+)%-(%d+)")
	if ev.ev == "pointerenter" or ev.ev == "pointerleave" then
		over[ev.key] = ev.ev == "pointerenter" and ev.pointerType ~= "touch"
		settle(ui)
	elseif ev.ev == "dismiss" then
		close(ui)
	elseif ev.key == "bar" then
		open = not open
		close(ui)
		ui.insert("root", if open then "stay" else "up")
		done(ui)
		summary(ui)
		ui.send("bar", "click", if open then "open" else "")
	elseif ev.key == "more" then
		all = not all
		done(ui)
	elseif ev.key == "whead" then
		unfoldedWatches = not unfoldedWatches
		watching(ui)
	elseif kind == "wend" or kind == "wopen" or kind == "wnew" or kind == "wseen" or kind == "wdrop" then
		local one = (if kind == "wend" or kind == "wopen" then watched.rows else watched.news)[tonumber(pane)]
		if not one or pressed then return end
		if (kind == "wend" or kind == "wdrop") and sure ~= one.id then
			sure = one.id
			watching(ui)
			ui.after(4000, function(later)
				if sure ~= one.id then return end
				sure = nil
				watching(later)
			end)
			return
		end
		pressed = true
		ui.after(700, function() pressed = false end)
		if one.pane and (kind == "wopen" or kind == "wnew") then
			close(ui)
			go(ui, one.pane)
		end
		ui.send(
			"watch",
			"click",
			(if kind == "wend" then "end" elseif kind == "wdrop" then "drop" elseif kind == "wseen" then "seen" else "open") .. " " .. one.id
		)
	elseif kind == "machine" then
		local machine = shownMachines[tonumber(pane)]
		if #machine.rows > 0 then
			peek = if peek == machine.address then nil else machine.address
			calm(ui)
		end
	elseif kind and kind:sub(1, 2) == "fl" and ev.ev == "click" then
		local i = tonumber(pane)
		local one = shownFlows[i]
		if not one then return end
		if kind == "flmore" then
			unfolded[one.id] = not unfolded[one.id]
			return flows(ui)
		end
		-- Stop turns into Resume under the pointer, so a second press right after the first does nothing.
		if pressed or (kind == "flact" and one.stopping) then return end
		pressed = true
		ui.after(1000, function() pressed = false end)
		if kind == "flopen" then
			close(ui)
			go(ui, one.pane)
		end
		local what = if kind == "flopen" then "open" elseif kind == "flseen" then "seen" elseif one.state == "stopped" then "resume" else "stop"
		ui.send("flow", "click", what .. " " .. one.id)
	elseif kind == "link" then
		-- Its button changes under the pointer, so a second press right after the first does nothing.
		if pressed then return end
		pressed = true
		ui.after(700, function() pressed = false end)
		local machine = shownMachines[tonumber(pane)]
		ui.send("link", "click", machine.what .. " " .. machine.address)
	elseif ev.ev == "focus" then
		writing = if built[pane] then pane else nil
	elseif ev.ev == "blur" then
		if writing == pane then writing = nil end
		settle(ui)
	elseif ev.ev == "input" then
		typed[pane] = ev.value
		ui.send("draft", "input", pane .. (if ev.value == "" then " none" else " some"))
	elseif ev.ev == "keydown" then
		if ev.value == "Enter" and typed[pane] then ui.send("reply-" .. pane, "submit", typed[pane]) end
	elseif kind == "send" then
		if typed[pane] then ui.send("reply-" .. pane, "submit", typed[pane]) end
	else
		if kind == "open" or kind == "helper" or kind == "calm" then
			close(ui)
			go(ui, pane)
		end
		-- A chat on a muted machine opens as any other.
		ui.send(if kind == "calm" then "open-" .. pane else ev.key, ev.ev, ev.value)
	end
end

return { mount = update, update = update, event = event }
