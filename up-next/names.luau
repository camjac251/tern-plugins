-- What a project and a chat are called.
local M = {}

M.repos = {} -- machine → folder → the name of the repository it is in, as host.luau found it

function M.project(cwd, host)
	local path = ((cwd or ""):gsub("\\", "/"):gsub("/+$", ""))
	if path == "~" or path:match("^%a:$") or path:match("^/home/[^/]+$") or path:match("^%a*:?/Users/[^/]+$") then return nil end
	-- A checkout like repo/worktrees/fix/issue still belongs to repo.
	return path:match("/([^/]+)/%.?worktrees/") or (M.repos[host] or {})[cwd] or path:match("([^/]+)$")
end

function M.key(text) return (text:lower():gsub("[ _-]", "")) end

-- An omp title without its icon and code: "PULL: Audio limit fix" → "Audio limit fix".
function M.task(title) return ((title or ""):gsub("^[\128-\255]+ [A-Z0-9]+: ", "")) end

-- A project's name as you'd write it: how the chat title spells it, else its folder tidied up.
function M.spelled(project, title)
	local words = ""
	for word in title:gmatch("%S+") do
		words = if words == "" then word else words .. " " .. word
		if M.key(words) == M.key(project) and words ~= project then return words end
		if #words > #project + 4 then break end
	end
	if #project <= 3 then return project:upper() end
	return (project:gsub("[-_]", " "):gsub("^%l", string.upper))
end

return M
