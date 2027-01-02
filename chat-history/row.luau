-- The History row under the tabs: an icon, its name and its shortcut, as the tabs above have them.
local ICON =
	'<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><path d="M8 4.8V8l2.2 1.4"/></svg>'

local function mount(ui)
	ui.el("open", "", "button")
	ui.classes("open", "past")
	ui.attr("open", "title", "Find a chat and go on with it")
	ui.el("icon", "open", "span")
	ui.classes("icon", "icon")
	ui.attr("icon", "aria-hidden", "true")
	ui.svg("icon", ICON)
	ui.el("name", "open", "span")
	ui.classes("name", "what")
	ui.text("name", "History")
	ui.el("keys", "open", "span")
	ui.classes("keys", "keys")
	ui.text("keys", "Ctrl+Alt+H")
	ui.bind("open", "click")
end

return { mount = mount, update = function() end, event = function(ui) ui.send("open", "click", "") end }
