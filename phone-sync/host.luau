-- Runs on the computer: tells a phone which plugins there are here that it could run, and hands over their files.
-- Whoever connects to this computer can ask, so it gives only what makes up a plugin: Luau, CSS and the manifest, right in
-- its folder. Anything else that lies there, in folders below it, or behind a link stays here.
local FOLDER = tern.plugin.dir:match("^(.*)[/\\]")
local MOST = 512 * 1024 -- bytes of one file, and of one plugin

local function files(id)
	local found, total = {}, 0
	for _, name in tern.fs.list(FOLDER .. "/" .. id) do
		if name ~= "plugin.toml" and not name:match("^[%w%-_]+%.luau$") and not name:match("^[%w%-_]+%.css$") then continue end
		-- With a size given, Tern reads no links.
		found[name] = tern.fs.read(FOLDER .. "/" .. id .. "/" .. name, MOST)
		total += #found[name]
		assert(total <= MOST, "too big for a phone")
	end
	return found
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

-- A plugin that a phone can run, which is one with a window half. This one goes onto a phone by hand.
local function plugin(id)
	if id == tern.plugin.id or not id:match("^[%w%-_]+$") then return nil end
	local ok, found = pcall(files, id)
	local manifest = "\n" .. (ok and found["plugin.toml"] or "")
	manifest = manifest:match("^(.-)\n%s*%[") or manifest -- what comes before its first table
	if manifest:match('\n%s*id%s*=%s*"([^"]*)"') ~= id or not found[manifest:match('\n%s*window%s*=%s*"([^"]+)"') or ""] then return nil end
	return { id = id, name = manifest:match('\n%s*name%s*=%s*"([^"]+)"') or id, stamp = stamp(found) }, found
end

tern.on("message", function(ev)
	if ev.data.op == "list" then
		local out = {}
		for _, id in tern.fs.list(FOLDER) do
			table.insert(out, (plugin(id)))
		end
		return out
	end
	if ev.data.op ~= "get" then return nil end
	local _, found = plugin(tostring(ev.data.id))
	return found
end)
