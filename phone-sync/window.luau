-- Runs on the phone: copies plugins of your computer into the phone's own plugins folder, when you say so. Tern can't
-- install one there itself, but it loads whatever is in that folder.
-- A plugin can type into every terminal the phone is connected to, and Tern keeps those of a computer off the phone for
-- that reason. So this asks each time, uses only the one computer you chose, and leaves alone what it didn't put there.
if tern.runtime.os ~= "ios" and tern.runtime.os ~= "android" then return end

local STEP = 5000 -- milliseconds between two looks at which computers are connected
local AGAIN = 300 -- seconds until a computer that stays connected is asked again
local MOST, PLUGINS = 1024 * 1024, 30 -- characters of one plugin, and how many of them
local FOLDER = tern.plugin.dir:match("^(.*)/")

local asked = {} -- computer → when it was asked last
local busy = false

-- What Tern checks its key under.
local function called(host) return host.address or host.name end

local function spoken(host)
	local hops = host.identity and host.identity.hops
	local own = hops and hops[#hops] and hops[#hops].host
	return own or host.name
end

-- Runs a step that anything from outside goes into. Whatever is wrong with it, the next look starts afresh.
local function guarded(fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if ok then return end
		busy = false
		tern.log.warn("phone-sync: " .. tostring(err))
	end
end

-- Changes with any of the files.
local function stamp(found)
	local parts = {}
	for name, bytes in found do
		table.insert(parts, name .. " " .. tern.sha256(bytes))
	end
	table.sort(parts)
	return tern.sha256(table.concat(parts, "\n"))
end

-- What this plugin put on the phone: id → { stamp, names, busy while it is being written }. A folder that isn't as it was
-- left is somebody else's by now.
local function ours(id)
	local one = (tern.kv.get("mine") or {})[id]
	if not one or one.busy then return one end
	local found = {}
	for _, name in one.names do
		local ok, bytes = pcall(tern.fs.read, `{FOLDER}/{id}/{name}`, MOST)
		found[name] = if ok then bytes else ""
	end
	return if stamp(found) == one.stamp then one else nil
end

local function note(id, one)
	local mine = tern.kv.get("mine") or {}
	mine[id] = one
	tern.kv.set("mine", mine)
end

-- The files of an answer in the order to write them in: the manifest last, without which Tern takes a folder for nothing.
local function checked(one, answer)
	assert(type(answer) == "table", "no files")
	local names, total = {}, 0
	for name, bytes in answer do
		assert(type(name) == "string" and type(bytes) == "string", "not a file")
		assert(name == "plugin.toml" or name:match("^[%w%-_]+%.luau$") or name:match("^[%w%-_]+%.css$"), "a strange name")
		total += #bytes
		table.insert(names, name)
	end
	assert(total <= MOST, "too big")
	assert(stamp(answer) == one.stamp, "not what you were asked about")
	local manifest = "\n" .. answer["plugin.toml"]
	manifest = manifest:match("^(.-)\n%s*%[") or manifest -- what comes before its first table
	assert(manifest:match('\n%s*id%s*=%s*"([^"]*)"') == one.id, "another plugin than it says")
	table.sort(names, function(a, b)
		if (a == "plugin.toml") ~= (b == "plugin.toml") then return b == "plugin.toml" end
		return a < b
	end)
	return names
end

-- Copies what you agreed to. Everything is here before the first file is written, because from then on Tern may start this
-- plugin anew at any moment. It then goes on with what is missing, as your yes is kept until all of it is there.
local function copy(cx, host, changed)
	local files = {}
	local function failed(later, err)
		busy = false
		tern.log.warn("phone-sync: " .. tostring(err))
		if later then later:toast("error", "Couldn't copy your plugins", "Phone Sync tries again in a few minutes.") end
	end
	local function put(later, i)
		local file = files[i]
		if not file then
			busy = false
			if later then later:toast("success", "Your plugins are up to date", `Copied from {spoken(host)}.`) end
			return
		end
		local function done(next)
			if file.names then
				note(file.one.id, { stamp = file.one.stamp, names = file.names })
				-- Your yes is used up.
				local agreed = tern.kv.get("agreed") or {}
				agreed[file.one.id] = nil
				tern.kv.set("agreed", agreed)
			end
			put(next, i + 1)
		end
		if file.first then
			local folder = FOLDER .. "/" .. file.one.id
			-- You may have put it there yourself meanwhile.
			if tern.fs.exists(folder) and not ours(file.one.id) then return failed(later, file.one.id .. " is there already") end
			note(file.one.id, { busy = true })
			tern.fs.mkdir(folder)
		end
		-- What is the same stays as it is, as Tern loads every plugin anew when a file changes.
		local there, old = pcall(tern.fs.read, file.path)
		if there and old == file.bytes then return done(later) end
		tern.fs.write(file.path, file.bytes):next(guarded(function(_, err, next)
			if err then return failed(next, err) end
			done(next)
		end))
	end
	local function fetch(later, i)
		local one = changed[i]
		if not one then return put(later, 1) end
		later.hosts:send(host.id, { op = "get", id = one.id }, { timeout_ms = 60000 }):next(guarded(function(answer, err, next)
			if err or not next then return failed(next, err or "the window is gone") end
			local ok, names = pcall(checked, one, answer)
			if not ok then return failed(next, `{one.id}: {names}`) end
			for n, name in names do
				table.insert(
					files,
					{ path = `{FOLDER}/{one.id}/{name}`, bytes = answer[name], one = one, first = n == 1, names = if n == #names then names else nil }
				)
			end
			fetch(next, i + 1)
		end))
	end
	fetch(cx, 1)
end

-- What is newer on the computer. What you put on the phone yourself isn't among it.
local function compare(list)
	local changed = {}
	for _, one in list do
		assert(type(one) == "table" and type(one.id) == "string" and type(one.name) == "string" and type(one.stamp) == "string", "not a plugin")
		assert(one.id:match("^[%w%-_]+$") and one.id ~= tern.plugin.id, "a strange name")
		local there, mine = tern.fs.exists(FOLDER .. "/" .. one.id), ours(one.id)
		if not there or mine and mine.stamp ~= one.stamp then table.insert(changed, one) end
	end
	table.sort(changed, function(a, b) return a.id < b.id end)
	return table.move(changed, 1, PLUGINS, 1, {}) -- the others come after these
end

local function ask(cx, host, list)
	local changed = compare(list)
	local agreed, names, mark, settled = tern.kv.get("agreed") or {}, {}, {}, true
	for _, one in changed do
		table.insert(names, one.name:sub(1, 40))
		table.insert(mark, one.id .. "=" .. one.stamp)
		settled = settled and agreed[one.id] == one.stamp
	end
	local all = table.concat(mark, " ")
	if #changed == 0 or all == tern.kv.get("put off") then
		busy = false
		return
	end
	-- You said yes to exactly this, and it was cut short.
	if settled and tern.kv.get("from") == called(host) then return copy(cx, host, changed) end
	local items = {
		{ label = "Copy to this phone", detail = table.concat(names, ", "), icon = "download", does = "copy" },
		{ label = "Not now", icon = "clock", does = "wait" },
	}
	if not tern.kv.get("from") then table.insert(items, { label = "Never from this computer", icon = "x", does = "never" }) end
	-- Two computers can have the same name, so its address is there too.
	for _, item in items do
		item.group = called(host)
	end
	cx:pick({ items = items, placeholder = `New on {spoken(host)}`, icon = "refresh-cw" }):next(guarded(function(item, _, later)
		local does = item and item.does
		if does == "copy" and later then
			agreed = {}
			for _, one in changed do
				agreed[one.id] = one.stamp
			end
			tern.kv.set("agreed", agreed)
			tern.kv.set("from", called(host))
			return copy(later, host, changed)
		end
		busy = false
		if does == "never" then
			tern.kv.set("not " .. called(host), true)
		else
			tern.kv.set("put off", all) -- until something else changes there
		end
	end))
end

local function look(cx)
	if busy then return end
	local from = tern.kv.get("from")
	for _, host in cx.hosts:list() do
		local name = called(host)
		if host.kind == "local" or host.state ~= "connected" then
			asked[name] = nil
			continue
		end
		if from and name ~= from or not from and tern.kv.get("not " .. name) then continue end
		if asked[name] and os.time() - asked[name] < AGAIN then continue end
		asked[name], busy = os.time(), true
		cx.hosts:send(host.id, { op = "list" }, { timeout_ms = 15000 }):next(guarded(function(list, _, later)
			if type(list) == "table" and later then return ask(later, host, list) end
			busy = false -- it has no Phone Sync, or isn't ready yet
		end))
		return
	end
end

tern.command({
	id = "look",
	title = "Phone Sync: Look for new plugins",
	icon = "refresh-cw",
	run = function(cx)
		tern.kv.set("put off", nil)
		table.clear(asked)
		look(cx)
	end,
})

tern.command({
	id = "forget",
	title = "Phone Sync: Choose another computer",
	icon = "refresh-cw",
	run = function(cx)
		for _, key in { "from", "agreed", "put off" } do
			tern.kv.set(key, nil)
		end
		for _, host in cx.hosts:list() do
			tern.kv.set("not " .. called(host), nil)
		end
		table.clear(asked)
		look(cx)
	end,
})

local function step(cx)
	tern.timer(STEP, step)
	if cx then look(cx) end
end
tern.timer(1000, step)
