--- A record's comments in a centered float, newest first, the ones mentioning you on top.

local api = require("airtable.api")
local float = require("airtable.float")
local format = require("airtable.format")
local notify = require("airtable.notify")

local M = {}

---Replaces @[user_id] with @DisplayName via the comment's mentioned map.
---@param text string
---@param mentioned table<string, { displayName: string? }>?
---@return string
local function resolve_mentions(text, mentioned)
	if not mentioned then
		return text
	end
	return (text:gsub("@%[([%w]+)%]", function(user_id)
		local user = mentioned[user_id]
		if user and user.displayName then
			return "@" .. user.displayName
		end
		return "@[" .. user_id .. "]"
	end))
end

---@param comment table
---@param viewer { id: string, email: string? }?
---@return boolean
function M.mentions(comment, viewer)
	if not viewer then
		return false
	end
	for id, user in pairs(comment.mentioned or {}) do
		if id == viewer.id or (viewer.email and user.email == viewer.email) then
			return true
		end
	end
	return false
end

---Newest first; the comments mentioning the viewer before the others.
---@param comments table[]
---@param viewer { id: string, email: string? }?
---@return { comment: table, mention: boolean }[]
function M.sorted(comments, viewer)
	local entries = vim.tbl_map(function(comment)
		return { comment = comment, mention = M.mentions(comment, viewer) }
	end, comments)
	table.sort(entries, function(a, b)
		if a.mention ~= b.mention then
			return a.mention
		end
		return (a.comment.createdTime or "") > (b.comment.createdTime or "")
	end)
	return entries
end

---@param comments table[]
---@param viewer { id: string, email: string? }?
---@return string[] lines
---@return { line: integer, col: integer, opts: table }[] highlights
function M.layout(comments, viewer)
	local lines, marks = {}, {}
	for _, entry in ipairs(M.sorted(comments, viewer)) do
		local comment = entry.comment
		local author = comment.author and comment.author.name or "Unknown"
		local date = comment.createdTime and format.date(comment.createdTime, "short_date") or ""
		local prefix = entry.mention and "@ " or "  "
		local header = string.format("%s%s  %s", prefix, date, author)
		table.insert(lines, header)
		table.insert(marks, {
			line = #lines - 1,
			col = 0,
			opts = { hl_group = entry.mention and "DiagnosticWarn" or "AirtableSection", end_col = #header },
		})
		local text = resolve_mentions(comment.text or "", comment.mentioned)
		for _, body in ipairs(vim.split(text, "\n", { plain = true })) do
			table.insert(lines, "    " .. body)
		end
		table.insert(lines, "")
	end
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines, marks
end

---Lists the comments, or says there are none. `<CR>` opens the record in the browser
---(Airtable has no link to a single comment).
---@param record_id string
---@param origin AirtableFocus? where the cursor goes back to on close
function M.open(record_id, origin)
	notify.loading("loading comments…")
	api.list_record_comments(record_id, function(comments, err)
		if err then
			notify.error(err)
			return
		end
		if #comments == 0 then
			notify.notify("No Comments", "this record has no comments", vim.log.levels.INFO)
			return
		end
		api.whoami(function(viewer)
			local lines, marks = M.layout(comments, viewer)
			float.open({
				title = "Comments",
				lines = lines,
				highlights = marks,
				origin = origin,
				cursor = 1,
				footer = "<CR> open record · q close",
				keys = {
					["<CR>"] = function(f)
						f.close()
						require("airtable.actions").with_record_url(record_id, function(url)
							vim.ui.open(url)
						end)
					end,
				},
			})
		end)
	end)
end

return M
