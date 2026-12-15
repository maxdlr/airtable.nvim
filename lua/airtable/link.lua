--- Airtable record URLs and ids.

local M = {}

--- Airtable ids are "rec" and 14 letters or digits.
local ID_PATTERN = "rec" .. ("%w"):rep(14)

---@param url any
---@return string? record id
function M.parse_url(url)
	if type(url) ~= "string" then
		return nil
	end
	return url:match("^https?://airtable%.com/app%w+/tbl%w+/[%w/]-(" .. ID_PATTERN .. ")%f[%W]")
end

---A record URL or id inside free text, like a picker query.
---@param text string
---@return string? record id
function M.find(text)
	for word in text:gmatch("%S+") do
		local id = M.parse_url(word) or word:match("^(" .. ID_PATTERN .. ")$")
		if id then
			return id
		end
	end
end

---What `open_record` accepts: a record URL, or an id of any length (`rec...`).
---@param id_or_url any
---@return string? record id
function M.resolve(id_or_url)
	if type(id_or_url) ~= "string" then
		return nil
	end
	local text = vim.trim(id_or_url)
	return M.parse_url(text) or text:match("^(rec%w+)$")
end

return M
