-- The History row and its command. The page itself runs on the machine the chats are on (page.luau).
local PAGE = "chat-history.page"

-- Opens the page on `host` once the window shows it. Any earlier it would open on the machine you come from.
local function arrive(cx, host, tries)
	if cx.hosts:current().id == host.id then return cx:new_block(PAGE, nil, "tab") end
	if tries == 0 then return cx:toast("error", "Couldn't open History", `Tern didn't switch to {host.name}.`) end
	tern.timer(100, function(later)
		if later then arrive(later, host, tries - 1) end
	end)
end

-- Opens the page on the first of `hosts` that has chats to show. `silent` is one that gave no answer.
local function try(cx, hosts, i, silent)
	local host = hosts[i]
	if not host and silent then
		return cx:toast("error", "Couldn't open History", `{silent} didn't answer. If Chat History is installed there, try again in a moment.`)
	end
	if not host then return cx:toast("info", "No chats found", "Chat History needs a connected Linux or macOS machine that has this plugin.") end
	cx.hosts:send(host.id, { op = "has" }, { timeout_ms = 5000 }):next(function(has, err, later)
		if has ~= true then return try(later, hosts, i + 1, if err then host.name else silent) end
		if later.hosts:current().id ~= host.id then later.hosts:switch(host.id) end
		arrive(later, host, 50)
	end)
end

local function open(cx)
	for _, pane in cx.session:panes() do
		if pane.block == PAGE then return cx.layout:focus(pane.pane) end
	end
	local here, hosts = cx.hosts:current().id, {}
	for _, host in cx.hosts:list() do
		if host.state == "connected" then table.insert(hosts, if host.id == here then 1 else #hosts + 1, host) end
	end
	try(cx, hosts, 1)
end

tern.command({ id = "open", title = "History: Resume a chat", icon = "history", keys = { "ctrl+alt+h" }, run = open })
tern.ui.mount("row", { ui = "row", slot = "sidebar.panel", model = {}, event = function(_, cx) open(cx) end })
