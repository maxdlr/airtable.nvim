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

--- Comments after the third (the oldest) fold to one line, and so do the very long ones.
M.FOLD_AFTER = 3
M.LONG = 8
M.SUMMARY_WIDTH = 40

---Short, for a header: "now", "5m", "2h", "yesterday", else the date.
---@param created string? Airtable date-time
---@param now integer? unix time, for tests
---@return string
function M.age(created, now)
	local time = created and format.parse_utc(created)
	if not time then
		return ""
	end
	local diff = math.max(0, (now or os.time()) - time)
	if diff < 60 then
		return "now"
	elseif diff < 3600 then
		return string.format("%dm", math.floor(diff / 60))
	elseif diff < 86400 then
		return string.format("%dh", math.floor(diff / 3600))
	elseif diff < 2 * 86400 then
		return "yesterday"
	end
	return format.date(created, "short_date", now)
end

---How many comments there are, how many mention the viewer, and the newest.
---@param comments table[]
---@param viewer { id: string, email: string? }?
---@param now integer? unix time, for tests
---@return { total: integer, mentions: integer, last: { author: string, age: string }? }
function M.stats(comments, viewer, now)
	local stats = { total = #comments, mentions = 0 }
	local newest
	for _, comment in ipairs(comments) do
		if M.mentions(comment, viewer) then
			stats.mentions = stats.mentions + 1
		end
		if not newest or (comment.createdTime or "") > (newest.createdTime or "") then
			newest = comment
		end
	end
	if newest then
		stats.last = {
			author = "@" .. (newest.author and newest.author.name or "Unknown"),
			age = M.age(newest.createdTime, now),
		}
	end
	return stats
end

---@param comment table
---@return string[] the text, mentions resolved, one entry per line
local function body_of(comment)
	return vim.split(resolve_mentions(comment.text or "", comment.mentioned), "\n", { plain = true })
end

---@param comments table[]
---@param viewer { id: string, email: string? }?
---@param opts { folded: table<string, boolean>?, now: integer? }?
---  folded: comment id -> folded or not, over the default (see `FOLD_AFTER`).
---@return string[] lines
---@return { line: integer, col: integer, opts: table }[] highlights
---@return { id: string, first: integer, last: integer, folded: boolean, mention: boolean }[] spans
---  the rows of each comment, 0-based, in order
function M.layout(comments, viewer, opts)
	opts = opts or {}
	local overrides = opts.folded or {}
	local lines, marks, spans = {}, {}, {}
	local function bar(row, text, hl)
		table.insert(marks, { line = row, col = 0, opts = { virt_text = { { text, hl } }, virt_text_pos = "inline", right_gravity = false } })
	end
	local function paint(row, from, to, hl)
		table.insert(marks, { line = row, col = from, opts = { hl_group = hl, end_col = to } })
	end
	for index, entry in ipairs(M.sorted(comments, viewer)) do
		local comment = entry.comment
		local author = comment.author or {}
		local name = "@" .. (author.name or "Unknown")
		local age = M.age(comment.createdTime, opts.now)
		local bar_hl = entry.mention and "AirtableMention" or "AirtableThread"
		local body = body_of(comment)
		local folded, summary_from = overrides[comment.id], nil
		if folded == nil then
			folded = index > M.FOLD_AFTER or #body > M.LONG
		end
		if #lines > 0 then
			table.insert(lines, "")
		end
		local first = #lines
		local header = name .. " · " .. age
		local who = M.is_viewer(author, viewer) and "AirtableMe" or "AirtablePerson"
		if folded then
			local summary = vim.trim(vim.iter(body):find(function(line)
				return vim.trim(line) ~= ""
			end) or "")
			if vim.fn.strchars(summary) > M.SUMMARY_WIDTH then
				summary = vim.fn.strcharpart(summary, 0, M.SUMMARY_WIDTH - 1) .. "…"
			end
			local prefix = header .. (entry.mention and "  @" or "") .. "  "
			table.insert(lines, prefix .. summary)
			summary_from = #prefix
			bar(first, "▸ ", bar_hl)
		else
			table.insert(lines, header .. (entry.mention and "  @" or ""))
			bar(first, "│ ", bar_hl)
		end
		paint(first, 0, #name, who)
		paint(first, #name, #header, "AirtableCue")
		if entry.mention then
			paint(first, #header + 2, #header + 3, "AirtableMention")
		end
		if folded then
			paint(first, summary_from, #lines[#lines], "Comment")
		else
			for _, text in ipairs(body) do
				table.insert(lines, text)
				bar(#lines - 1, "│ ", bar_hl)
				for id, user in pairs(comment.mentioned or {}) do
					local token = "@" .. (user.displayName or "")
					local from = user.displayName and text:find(token, 1, true)
					if from then
						local me = viewer ~= nil and (id == viewer.id or M.is_viewer(user, viewer))
						paint(#lines - 1, from - 1, from - 1 + #token, me and "AirtableMention" or "AirtablePerson")
					end
				end
			end
		end
		table.insert(spans, { id = comment.id, first = first, last = #lines - 1, folded = folded, mention = entry.mention })
	end
	return lines, marks, spans
end

---@param user { id: string?, email: string? }
---@param viewer { id: string, email: string? }?
---@return boolean
function M.is_viewer(user, viewer)
	return viewer ~= nil and ((user.id ~= nil and user.id == viewer.id) or (viewer.email ~= nil and user.email == viewer.email))
end

---One comment in full, in a centered float: `q` and `<Esc>` close it.
---@param comment table
---@param viewer { id: string, email: string? }?
---@param origin AirtableFocus? where the cursor goes back to on close
function M.show(comment, viewer, origin)
	local lines, marks = M.layout({ comment }, viewer, { folded = { [comment.id] = false } })
	float.open({ title = "Comment", lines = lines, highlights = marks, origin = origin, footer = "q close" })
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
			local open = {}
			for _, comment in ipairs(comments) do
				open[comment.id] = false
			end
			local lines, marks = M.layout(comments, viewer, { folded = open })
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
