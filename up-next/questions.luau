-- Reading what a chat asks you: the box omp draws for it, or the last question in what it said.
local function plain(text)
	-- Headings and code say little on their own.
	text = ("\n" .. text):gsub("```.-```", " "):gsub("\n#+ [^\n]*", "\n"):gsub("<[^>\n]+>", ""):gsub("!?%[([^%]]*)%]%([^)]*%)", "%1"):gsub("[*`]", "")
	return text
end

-- Whether a line has letters, in any script, and not only signs such as "·", "—" or an emoji.
local function worded(line) return line:match("[%w\195-\225\227-\237]") ~= nil end

local function short(text)
	text = text:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
	local cut = utf8.offset(text, 141)
	return if cut then text:sub(1, cut - 1) .. "…" else text
end

-- The first or the last so many bytes of a text, without cutting a letter in two.
local function inside(text, at) return (text:byte(at) or 0) // 64 == 2 end
local function head(text, count)
	while inside(text, count + 1) do
		count -= 1
	end
	return text:sub(1, count)
end
local function tail(text, count)
	local from = #text - count + 1
	while inside(text, from) do
		from += 1
	end
	return text:sub(from)
end

-- The box an omp chat waits on, read from what omp draws in its pane: its question, its choices, its buttons.
local LONG = 200 -- a longer command does not fit the sidebar, so it is approved in its tab

local function each(node, visit)
	visit(node)
	for _, child in ipairs(node.c or {}) do
		each(child, visit)
	end
end

local function byRole(node, role)
	local found = {}
	each(node, function(n)
		if n.p and n.p.role == role then table.insert(found, n) end
	end)
	return found
end

-- The words of a text property: a string, or styled pieces.
local function flat(prop)
	if type(prop) == "string" then return prop end
	local out = {}
	for _, piece in ipairs(prop or {}) do
		table.insert(out, if type(piece) == "table" then piece.t or "" else tostring(piece))
	end
	return table.concat(out)
end

local function said(node)
	local out = {}
	each(node, function(n)
		local p = n.p or {}
		local line = flat(p.text or p.label or p.spans)
		if line ~= "" then table.insert(out, line) end
	end)
	return table.concat(out, "\n")
end

local function utf16(text)
	local n = 0
	for _, code in utf8.codes(text) do
		n += if code > 0xFFFF then 2 else 1
	end
	return n
end

-- The command a shell approval runs, or nil. omp draws it rewritten, so take the call's own text and check it is as
-- long as what omp drew. In a long chat that takes a while, so it is looked up once for each box, and again (`fresh`)
-- when you answer.
local commands = {} -- pane → { drawing, tries, command } of the box last read
local function command(cx, pane, tool, shell, fresh)
	local drawn, found = 0, nil
	for _, row in ipairs(shell.p.presentation and shell.p.presentation.rows or {}) do
		if row.range then drawn = math.max(drawn, row.range[2]) end
	end
	local drawing = tool .. tern.json.encode(shell.p.presentation or {})
	local known = commands[pane]
	if not known or known.drawing ~= drawing then
		known = { drawing = drawing, tries = 0 }
		commands[pane] = known
	end
	if not fresh and (known.command or known.tries >= 3) then return known.command end
	known.tries += 1
	known.command = nil
	local turns = cx.agents:transcript(pane, { last = 1 })
	for _, call in ipairs(turns[1] and turns[1].tools or {}) do
		if call.name == tool and call.status == "running" and call.command then
			if found then return nil end -- several calls: which one asks is not known
			found = call.command
		end
	end
	known.command = if found and utf8.len(found) and utf16(found) == drawn then found else nil
	return known.command
end

-- One node of what a chat draws, with its children. A whole chat takes Tern longer to read than a plugin may run.
local function piece(cx, pane, id, nodes)
	local tree = cx.session:surface(pane, { root = id, nodes = nodes or 400, depth = if nodes == 1 then 0 else nil })
	if type(tree) == "table" and tree.main then return tree.main, tree.surface.id end
	return nil
end

local function readBox(cx, pane, fresh)
	-- omp shows what it asks above the message field: an approval, or the card of a question.
	local root, sf = piece(cx, pane, "dock/composer/approval")
	if not root then
		root, sf = piece(cx, pane, "dock/composer/ask")
	end
	if not root then return nil end
	local buttons = {}
	for _, role in { "omp.actions", "omp.swipe.buttons" } do
		for _, row in byRole(root, role) do
			for _, button in ipairs(row.c or {}) do
				local act = button.p and button.p.actions and button.p.actions.click
				if act then buttons[act] = buttons[act] or button.id end
			end
		end
	end
	local found = { sf = sf, buttons = buttons, choices = {} }

	local title, details = byRole(root, "omp.approval.title")[1], byRole(root, "omp.approval.details")[1]
	if title and buttons.approve and buttons.deny then
		found.kind, found.text = "allow", said(title)
		local cut = false -- omp shows only part of it
		each(root, function(n)
			if n.more or (n.p and n.p.actions and n.p.actions.click == "expand") then cut = true end
		end)
		local shell = byRole(root, "omp.approval.shell")[1]
		if shell and shell.k == "shell" then
			found.code = command(cx, pane, found.text, shell, fresh)
			found.whole = found.code ~= nil
		elseif details then
			found.code = said(details)
			found.whole = found.code ~= "" and not cut
		end
		-- Who asks and why, which omp shows above the call.
		local notes = byRole(root, "omp.approval.notes")[1]
		if notes and found.code then found.code = said(notes) .. "\n" .. found.code end
		found.whole = found.whole and #found.code <= LONG
		return found
	end

	-- An `ask` of yes/no cards draws them as a deck. Its top card is the question, until each has its answer.
	if byRole(root, "omp.swipe.deck")[1] then
		local top = byRole(root, "omp.swipe.card")[1]
		found.kind = "ask"
		if not top then
			found.text, found.submit = "That's every card", true
			return found
		end
		found.at = top.id
		found.text = said(byRole(top, "omp.swipe.copy")[1] or top)
		found.steps = (tonumber(top.id:match("k(%d+)$")) or 0) + 1 .. " of " .. #byRole(root, "omp.swipe.pips")
		for _, stamp in byRole(top, "omp.swipe.stamp") do
			local act = stamp.id:match("/(%a+)$")
			if act ~= "skip" then table.insert(found.choices, { label = flat(stamp.p.text), act = act }) end
		end
		return found
	end

	-- omp's `ask` tool draws a form, with one field open at a time. Extensions ask with an older card of single questions.
	local open = byRole(root, "omp.ask.open")[1]
	local list, field = open and byRole(open, "omp.ask.options")[1], open and byRole(open, "omp.ask.field")[1]
	local texts = byRole(root, "omp.ask.text")
	local question = open
		and (byRole(open, "omp.ask.question")[1] or (field and byRole(field, "omp.ask.label")[1]) or byRole(open, "omp.ask.legend")[1] or texts[#texts])
	if question and (list or field) then
		found.kind, found.text, found.list, found.form = "ask", said(question):gsub(" %*$", ""), list and list.id, field ~= nil
		found.at = (field or list).id
		local steps = byRole(root, "omp.ask.card.progress")[1]
		found.steps = steps and said(steps)
		for _, item in ipairs(list and list.c or {}) do
			local p = item.p or {}
			if p.role == "omp.ask.check" then found.several = true end
			if (p.role or ""):match("^omp%.ask%.other") or item.id:match("/other$") then
				found.own = item.id
			elseif not p.disabled then -- one that is off can't be picked, and Submit would send another
				table.insert(found.choices, { id = item.id, label = flat(p.label), on = p.icon == "check" or (field ~= nil and p.tone == "accent") })
			end
		end
		local done, all = (found.steps or ""):match("(%d+)%D+(%d+)")
		if field then
			if not list then
				each(field, function(n)
					if n.k == "editor" or n.k == "input" then found.own = n.id end
				end)
				if not found.own then return nil end
			end
			found.sole = done == nil
			local after = "open:" .. (tonumber(field.id:match("q(%d+)$")) or -2) + 1
			each(root, function(n)
				if n.p and n.p.actions and n.p.actions.click == after then found.leads = { id = n.id, act = after } end
			end)
			found.next = found.leads ~= nil
			found.submit = not found.next and (if found.sole then found.several == true else done == all)
			found.finish = not found.next and not found.sole and done ~= all
			return found
		end
		-- Submit sends every question of the card, so with some still open a question with several picks leads to the next.
		local at = tonumber(list.id:match("q(%d+)$"))
		found.submit = if done then done == all else found.several == true
		if found.several and not found.submit then
			found.next = at ~= nil and at + 1 < tonumber(all)
			local picked = false
			for _, choice in found.choices do
				picked = picked or choice.on
			end
			found.finish = picked and not found.next
		end
		return found
	end
	return nil
end

local function box(cx, pane, fresh)
	local ok, found = pcall(readBox, cx, pane, fresh)
	return if ok then found else nil
end

-- Whether an omp chat's composer is empty. Sending a reply would clear what you had typed there.
local function free(cx, pane)
	local ok, input = pcall(piece, cx, pane, "dock/composer/composer/line/input", 1)
	return ok and input ~= nil and input.k == "editor" and flat(input.p.text) == ""
end

-- The question a dialog asks.
local function asked(root)
	local one = byRole(root, "omp.ask.question")[1]
	return one and said(one)
end

-- Whether two readings are the same question, so that an answer never lands on another one. Two can have the same words,
-- so its place in the card counts too.
local function mark(b)
	local out = { b.kind, b.sf or "", b.at or "", b.text, b.code or "", tostring(b.whole) }
	for _, choice in b.choices do
		table.insert(out, (choice.id or choice.act) .. " " .. choice.label)
	end
	return table.concat(out, "\0")
end

-- For chats without such a box: the last question in a text.
local function question(text)
	local found
	for sentence in (plain(text):gsub("([.!?])%s+", "%1\n")):gmatch("[^\n]+") do
		if sentence:match("%?[%s\"')]*$") or sentence:match("？%s*$") then found = sentence end
	end
	return found and short(found)
end

-- What a finished message asks you at its end.
local function closing(message)
	local last
	for line in plain(message):gmatch("[^\n]+") do
		if worded(line) then last = line end
	end
	return last and question(last)
end

local function opening(message)
	for line in plain(message):gmatch("[^\n]+") do
		if worded(line) then
			local sentence = line:match("^.-[.!?]%f[%s]")
			return short(if sentence and #sentence > 24 then sentence else line)
		end
	end
	return nil
end

-- What a finished chat said last.
local function lastWords(message)
	local out = {}
	for line in plain(message):gmatch("[^\n]+") do
		if worded(line) then table.insert(out, (line:gsub("^%s+", ""))) end
	end
	local text = table.concat(out, "\n")
	return if #text > 1200 then head(text, 1200) .. "…" else text
end

-- The last message without the line omp ends a turn with: "12.4s · 553 tok · $0.07 this turn".
local function lastMessage(agent)
	local text = agent.last_message or ""
	-- Only how it opens and ends is shown.
	if #text > 4000 then text = head(text, 2000) .. "\n" .. tail(text, 2000) end
	local rest, last = text:match("^(.*)\n([^\n]*)$")
	if not last then
		rest, last = "", text
	end
	if last:find(" tok", 1, true) and last:find(" this turn", 1, true) then return (rest:match("^(.*)\n·%s*$") or rest) end
	return text
end

return {
	short = short,
	each = each,
	byRole = byRole,
	flat = flat,
	piece = piece,
	box = box,
	free = free,
	mark = mark,
	asked = asked,
	question = question,
	closing = closing,
	opening = opening,
	lastWords = lastWords,
	lastMessage = lastMessage,
	commands = commands,
}
