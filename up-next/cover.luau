-- Covers the names in the sidebar for a screenshot. It stays on over a restart, so that nothing comes back by itself.
local covered = tern.kv.get("covered") == true
local function cover() tern.css("covered", if covered then tern.fs.read(tern.plugin.dir .. "/cover.css") else "") end
if covered then cover() end

tern.command({
	id = "cover",
	title = "Sidebar: Hide or show names",
	icon = "eye-off",
	keys = { "ctrl+alt+shift+z" },
	run = function()
		covered = not covered
		tern.kv.set("covered", covered)
		cover()
	end,
})

return {}
