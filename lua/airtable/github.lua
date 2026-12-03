-- GitHub PR links, through prs.nvim. Without it, none of this shows up.

local M = {}

---@return table? prs.hover
local function hover()
	local ok, mod = pcall(require, "prs.hover")
	return ok and mod or nil
end

---@return boolean
function M.available()
	return hover() ~= nil
end

---@param url string?
---@return string? repo owner/name
---@return integer? number
function M.parse(url)
	local h = hover()
	if h and url then
		return h.parse_url(url)
	end
end

---@return boolean false when the cursor isn't on a PR link
function M.hover_at_cursor()
	local h = hover()
	return h ~= nil and h.at_cursor()
end

---@param repo string
---@param number integer
function M.open(repo, number)
	require("prs").view(number, repo)
end

return M
