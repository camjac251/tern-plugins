-- Plays a computer and a phone: both halves run here, each with files and storage of its own. Run with `lune run`.
local luau, process, fs, serde = require("@lune/luau"), require("@lune/process"), require("@lune/fs"), require("@lune/serde")

local function source(name) return fs.readFile("phone-sync/" .. name .. ".luau") end

-- One machine's `tern`. Its files are path → bytes, and everything it waits for answers at once.
local function machine(os_, files)
	local stored, hooks, timers, commands = {}, {}, {}, {}
	local function soon(...)
		local answer = table.pack(...)
		return { next = function(_, fn) fn(table.unpack(answer, 1, answer.n)) end }
	end
	local me = { files = files, written = {}, hooks = hooks, toasts = {}, asked = {}, warned = {}, commands = commands }
	local tern
	tern = {
		runtime = { os = os_ },
		plugin = { id = "phone-sync", dir = "/plugins/phone-sync" },
		sha256 = function(data) return serde.hash("sha256", data) end,
		log = { warn = function(text) table.insert(me.warned, text) end },
		kv = { get = function(key) return stored[key] end, set = function(key, value) stored[key] = value end },
		on = function(name, fn) hooks[name] = fn end,
		command = function(one) commands[one.id] = one.run end,
		timer = function(_, fn) timers[1] = fn end,
		fs = {
			read = function(path) return files[path] or error("no such file") end,
			exists = function(path)
				for one in files do
					if one == path or one:sub(1, #path + 1) == path .. "/" then return true end
				end
				return false
			end,
			mkdir = function() end,
			list = function(folder)
				local names, seen = {}, {}
				for path in files do
					local name = if path:sub(1, #folder + 1) == folder .. "/" then path:sub(#folder + 2):match("^[^/]+") else nil
					if name and not seen[name] then
						seen[name] = true
						table.insert(names, name)
					end
				end
				assert(#names > 0, "not a folder")
				table.sort(names)
				return names
			end,
			write = function(path, bytes)
				if me.cut and #me.written >= me.cut then error("Tern starts the plugin anew") end
				files[path] = bytes
				table.insert(me.written, path)
				return soon(nil, nil, me.cx)
			end,
		},
	}
	me.cx = {
		toast = function(_, level, text) table.insert(me.toasts, level .. ": " .. text) end,
		pick = function(_, opts)
			table.insert(me.asked, opts.items[1].detail)
			for _, item in opts.items do
				if item.does == me.answer then return soon(item, nil, me.cx) end
			end
			return soon(nil, nil, me.cx)
		end,
		hosts = {
			list = function() return me.hosts end,
			send = function(_, id, data) return soon(me.computers[id](data), nil, me.cx) end,
		},
	}
	function me.tick() timers[1](me.cx) end
	function me.start(name)
		luau.load(source(name), { environment = { tern = tern }, debugName = name })()
		return me
	end
	return me
end

local function pair(plugins, answer)
	local computer = machine("linux", plugins).start("host")
	local phone = machine("ios", { ["/plugins/phone-sync/plugin.toml"] = "old" })
	phone.answer = answer
	phone.hosts = { { id = 1, name = "desk", address = "me@desk", kind = "remote", state = "connected" } }
	phone.computers = { function(data) return computer.hooks.message({ data = data }) end }
	return phone.start("window"), computer
end

-- The connection drops and comes back, after which the computer is asked again.
local function again(phone)
	phone.hosts[1].state = "reconnecting"
	phone.tick()
	phone.hosts[1].state = "connected"
	phone.tick()
end

local LIST = 'id = "list"\nname = "List"\nwindow = "window.luau"'
local function example()
	return {
		["/plugins/list/plugin.toml"] = LIST,
		["/plugins/list/window.luau"] = "shows()",
		["/plugins/list/list.css"] = ".row {}",
		["/plugins/list/README.md"] = "words",
		["/plugins/list/secrets.json"] = "a key",
		["/plugins/list/.env"] = "a key",
		["/plugins/list/tests/run.luau"] = "a test",
		["/plugins/engine/plugin.toml"] = 'id = "engine"\nname = "Engine"\nhost = "host.luau"',
		["/plugins/engine/host.luau"] = "private()",
		["/plugins/odd/plugin.toml"] = "id = 'else'\nname = 'Odd'\nwindow = 'window.luau'\n[x]\nid = \"odd\"\nwindow = \"window.luau\"",
		["/plugins/odd/window.luau"] = "shows()",
		["/plugins/deep/plugin.toml"] = 'id = "deep"\nname = "Deep"\nwindow = "src/window.luau"',
		["/plugins/phone-sync/plugin.toml"] = 'id = "phone-sync"\nname = "Phone Sync"\nwindow = "window.luau"',
	}
end

local function same(is, should)
	if is ~= should then error(`is {is} and should be {should}`, 2) end
end

local failed, count = 0, 0
local function test(name, fn)
	count += 1
	local ok, err = pcall(fn)
	if ok then return end
	failed += 1
	print(`✗ {name}\n  {tostring(err):match("^[^\n]*")}`)
end

test("a phone gets the code of the plugins it can run and nothing else, the manifest last", function()
	local phone, computer = pair(example(), "copy")
	phone.tick()
	same(table.concat(phone.asked, "|"), "List")
	same(table.concat(phone.written, " "), "/plugins/list/list.css /plugins/list/window.luau /plugins/list/plugin.toml")
	same(phone.toasts[1], "success: Your plugins are up to date")
	again(phone)
	same(#phone.asked, 1)
	for _, id in { "engine", "odd", "deep", "phone-sync", "..", "list/tests", "/etc" } do
		same(computer.hooks.message({ data = { op = "get", id = id } }), nil)
	end
end)

test("nothing is copied before you said yes, and it asks again only when something changed", function()
	local phone, computer = pair(example(), "wait")
	phone.tick()
	again(phone)
	same(#phone.asked, 1)
	computer.files["/plugins/list/window.luau"] = "newer"
	again(phone)
	same(#phone.asked, 2)
	same(#phone.written, 0)
end)

test("an update is asked about too", function()
	local phone, computer = pair(example(), "copy")
	phone.tick()
	computer.files["/plugins/list/window.luau"] = "newer"
	phone.answer = "wait"
	again(phone)
	same(#phone.asked, 2)
	same(phone.files["/plugins/list/window.luau"], "shows()")
end)

test("a plugin you put on the phone yourself stays as it is", function()
	local phone = pair(example(), "copy")
	phone.files["/plugins/list/window.luau"] = "mine"
	phone.tick()
	same(#phone.asked, 0)
	same(phone.files["/plugins/list/window.luau"], "mine")
end)

test("one you replaced yourself after it was copied stays too, and one you deleted is asked about", function()
	local phone, computer = pair(example(), "copy")
	phone.tick()
	phone.files["/plugins/list/window.luau"] = "mine"
	computer.files["/plugins/list/window.luau"] = "newer"
	again(phone)
	same(phone.files["/plugins/list/window.luau"], "mine")
	for path in table.clone(phone.files) do
		if path:find("/list/") then phone.files[path] = nil end
	end
	phone.answer = "wait"
	again(phone)
	same(#phone.asked, 2)
	same(phone.files["/plugins/list/window.luau"], nil)
end)

test("cut short between two plugins, neither your own nor one you deleted is written over", function()
	local both = example()
	both["/plugins/next/plugin.toml"] = 'id = "next"\nname = "Next"\nwindow = "window.luau"'
	both["/plugins/next/window.luau"] = "next()"
	for _, deleted in { false, true } do
		local phone = pair(table.clone(both), "copy")
		phone.cut = if deleted then 4 else 1
		phone.tick()
		phone.cut = nil
		if deleted then
			for path in table.clone(phone.files) do
				if path:find("/list/") then phone.files[path] = nil end
			end
			phone.answer = "wait"
		else
			phone.files["/plugins/next/window.luau"] = "mine"
		end
		phone.start("window")
		phone.tick()
		same(phone.files["/plugins/next/window.luau"], if deleted then "next()" else "mine")
		same(phone.files["/plugins/list/window.luau"], if deleted then nil else "shows()")
	end
end)

test("cut short, and then back to how it was on the computer, it still ends up whole", function()
	local phone, computer = pair(example(), "copy")
	phone.tick()
	computer.files["/plugins/list/list.css"], computer.files["/plugins/list/window.luau"] = "new", "new"
	phone.cut = #phone.written + 1
	again(phone)
	same(phone.files["/plugins/list/list.css"], "new")
	phone.cut = nil
	computer.files["/plugins/list/list.css"], computer.files["/plugins/list/window.luau"] = ".row {}", "shows()"
	phone.start("window")
	phone.tick()
	same(phone.files["/plugins/list/list.css"], ".row {}")
	same(#phone.asked, 3)
end)

test("what is not exactly what you were asked about is not written", function()
	local bad = {
		function(answer) answer["window.luau"] = "something else" end,
		function(answer) answer["more.luau"] = "x" end,
		function(answer) answer["../other/window.luau"] = "x" end,
		function(answer) answer["/etc/passwd"] = "x" end,
		function(answer) answer["a\\b.luau"] = "x" end,
		function(answer) answer["window.luau"] = 7 end,
	}
	for _, spoil in bad do
		local phone = pair(example(), "copy")
		local honest = phone.computers[1]
		phone.computers[1] = function(data)
			local answer = honest(data)
			if data.op == "get" then spoil(answer) end
			return answer
		end
		phone.tick()
		same(#phone.written, 0)
		same(phone.toasts[1], "error: Couldn't copy your plugins")
	end
end)

test("an answer that makes no sense is left, and the next one is heard", function()
	for _, odd in { 7, { 7 }, { { id = "../other", name = "x", stamp = "x" } }, { { id = "phone-sync", name = "x", stamp = "x" } }, { { id = "a" } } } do
		local phone = pair(example(), "copy")
		local honest = phone.computers[1]
		phone.computers[1] = function() return odd end
		phone.tick()
		same(#phone.asked, 0)
		phone.computers[1] = honest
		again(phone)
		same(#phone.written, 3)
	end
end)

test("cut short by Tern, it goes on with what you agreed to without asking twice", function()
	local phone = pair(example(), "copy")
	phone.cut = 1
	phone.tick()
	same(#phone.written, 1)
	phone.cut = nil
	phone.start("window")
	phone.tick()
	same(#phone.asked, 1)
	same(phone.files["/plugins/list/plugin.toml"], LIST)
end)

test("once you chose a computer no other one is asked, also when it has the same name", function()
	local phone = pair(example(), "copy")
	phone.tick()
	local heard = 0
	table.insert(phone.hosts, { id = 2, name = "desk", address = "me@server", kind = "remote", state = "connected" })
	phone.computers[2] = function()
		heard += 1
		return {}
	end
	for _ = 1, 3 do
		phone.tick()
	end
	phone.commands.look(phone.cx)
	phone.tick()
	same(heard, 0)
end)

test("in a window on a computer it does nothing", function()
	local phone = machine("windows", {})
	phone.start("window")
	same(next(phone.commands), nil)
end)

print(`{count - failed} of {count} tests passed`)
process.exit(if failed > 0 then 1 else 0)
