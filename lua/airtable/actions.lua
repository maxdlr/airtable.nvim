--- What can be done with a record, as menu items. Every item has an id, so it can also
--- be bound to a key (`keys` option, see airtable.keys).

local api = require("airtable.api")
local config = require("airtable.config")
local edit = require("airtable.edit")
local focus = require("airtable.focus")
local format = require("airtable.format")
local github = require("airtable.github")
local honcho = require("honcho")
local notify = require("airtable.notify")
local style = require("airtable.style")

local M = {}

---airtable.view requires this module.
local function view()
	return require("airtable.view")
end

M.TITLE_URL_SEPARATOR = " — "

---@class AirtableActionContext
---@field origin AirtableFocus where to go back to once the menu is gone
---@field before_open fun()? runs before a record is opened in a window (the picker closes)

---@param ctx AirtableActionContext?
---@return AirtableActionContext
local function context(ctx)
	return ctx or { origin = focus.capture() }
end

---@param ctx AirtableActionContext
local function after(ctx)
	return function()
		focus.restore(ctx.origin)
	end
end

---@param record_id string
---@param fn fun(url: string)
function M.with_record_url(record_id, fn)
	api.record_url(record_id, function(url, err)
		if err then
			notify.error(err)
			return
		end
		fn(url)
	end)
end

---The record's name: the `buffer.name.field` value, on one line.
---@param record AirtableRecord
---@return string
function M.title_of(record)
	local name = config.options.buffer.name
	local title = format.field(record.fields[(name and name.field) or ""])
	return (vim.trim((title:gsub("%s*\n%s*", " "))))
end

---A record's URL as `copy_format` wants it.
---@param record AirtableRecord
---@param url string
---@return string
function M.link_text(record, url)
	local mode = config.options.copy_format
	local title = M.title_of(record)
	if title == "" or mode == "url" then
		return url
	end
	if mode == "markdown" then
		return string.format("[%s](%s)", title, url)
	end
	return title .. M.TITLE_URL_SEPARATOR .. url
end

---One record after the other: the first request fills the table id cache.
---@param records AirtableRecord[]
---@param fn fun(urls: string[])
function M.with_record_urls(records, fn)
	local urls = {}
	local function step(i)
		if i > #records then
			fn(urls)
			return
		end
		M.with_record_url(records[i].id, function(url)
			urls[i] = url
			step(i + 1)
		end)
	end
	step(1)
end

---@param text string
---@param what string shown in the toast
local function copy(text, what)
	vim.fn.setreg("+", text)
	notify.notify("Copied", what, vim.log.levels.INFO)
end

---Copies every record's link, one per line, in `copy_format`.
---@param records AirtableRecord[]
---@param done fun()?
function M.copy_records(records, done)
	M.with_record_urls(records, function(urls)
		local lines = {}
		for i, record in ipairs(records) do
			lines[i] = M.link_text(record, urls[i])
		end
		copy(table.concat(lines, "\n"), #lines == 1 and lines[1] or (#lines .. " record URLs copied"))
		if done then
			done()
		end
	end)
end

---What can be done with a record from anywhere. `open` is for the picker.
---@param record AirtableRecord
---@param ctx AirtableActionContext?
---@return table<string, HonchoItem>
function M.record_actions(record, ctx)
	ctx = context(ctx)
	local function leave()
		if ctx.before_open then
			ctx.before_open()
		end
	end
	return {
		open = {
			icon = style.ICONS.record,
			label = "Open record",
			color = style.MENU.navigate,
			desc = "in a buffer",
			action = function()
				leave()
				view().open(record.id)
			end,
		},
		open_split = {
			icon = style.ICONS.split,
			label = "Open in split",
			color = style.MENU.navigate,
			desc = "to the right",
			action = function()
				leave()
				view().open(record.id, { split = true })
			end,
		},
		browser = {
			icon = style.ICONS.browser,
			label = "Open in browser",
			color = style.MENU.browser,
			action = function()
				M.with_record_url(record.id, function(url)
					vim.ui.open(url)
					after(ctx)()
				end)
			end,
		},
		copy_url = {
			icon = style.ICONS.copy,
			label = "Copy record URL",
			color = style.MENU.copy,
			action = function()
				M.copy_records({ record }, after(ctx))
			end,
		},
		comments = {
			icon = style.ICONS.comments,
			label = "Browse comments",
			color = style.MENU.navigate,
			action = function()
				require("airtable.comments").open(record.id, ctx.origin)
			end,
		},
	}
end

---@param field string
---@return string
function M.edit_id(field)
	return "edit:" .. field
end

---The field under the cursor: opening a link in it (a GitHub PR also in prs.nvim) and
---copying its value.
---@param session AirtableSession
---@param entry AirtableBufferField
---@param ctx AirtableActionContext
---@return table<string, HonchoItem>
local function field_actions(session, entry, ctx)
	local found = {}
	local text = format.display(session.record.fields[entry.field], entry.date_format, "datetime")
	local url = text:match("https?://[^%s%)%]>\"']+")
	if url then
		found.open_link = {
			icon = style.ICONS.link,
			label = "Open link",
			color = style.MENU.browser,
			desc = url,
			action = function()
				vim.ui.open(url)
				after(ctx)()
			end,
		}
		local repo, number = github.parse(url)
		if repo then
			found.open_pr = {
				icon = style.ICONS.pull_request,
				label = "Open PR in a buffer",
				color = style.MENU.navigate,
				desc = string.format("%s#%d", repo, number),
				action = function()
					github.open(repo, number)
				end,
			}
		end
	end
	if text ~= "" then
		found.copy_field = {
			icon = style.ICONS.copy,
			label = "Copy " .. entry.field,
			color = style.MENU.copy,
			action = function()
				copy(text, entry.field .. " copied")
				after(ctx)()
			end,
		}
	end
	return found
end

---Every action of the record buffer by id, the ones about the field under the cursor
---(`open_link`, `open_pr`, `copy_field`) only when there is one.
---@param session AirtableSession
---@param ctx AirtableActionContext?
---@return table<string, HonchoItem>
function M.buffer_actions(session, ctx)
	ctx = context(ctx)
	local actions = M.record_actions(session.record, ctx)
	actions.open = nil
	actions.refresh = {
		icon = style.ICONS.refresh,
		label = "Refresh",
		color = style.MENU.muted,
		action = function()
			view().refresh(session)
			after(ctx)()
		end,
	}
	actions.help = {
		icon = style.ICONS.help,
		label = "Help",
		color = style.MENU.muted,
		desc = "keys and actions",
		action = function()
			M.open_help(session, ctx.origin)
		end,
	}
	for _, entry in ipairs(config.options.buffer.editable or {}) do
		actions[M.edit_id(entry.field)] = edit.item(entry, function()
			view().edit(session, entry, ctx.origin)
		end)
	end
	local field = view().field_at_cursor(session)
	if field then
		for id, item in pairs(field_actions(session, field, ctx)) do
			actions[id] = item
		end
	end
	local comment = view().comment_at_cursor(session)
	if comment then
		actions.show_comment = {
			icon = style.ICONS.comments,
			label = "Show comment",
			color = style.MENU.navigate,
			desc = "@" .. (comment.author and comment.author.name or "Unknown"),
			action = function()
				require("airtable.comments").show(comment, session.viewer, ctx.origin)
			end,
		}
	end
	return actions
end

---@return { name: string, ids: string[] }[]
local function groups()
	local edits = vim.tbl_map(function(entry)
		return M.edit_id(entry.field)
	end, config.options.buffer.editable or {})
	return {
		{ name = "record", ids = { "browser", "copy_url", "comments", "open_split", "help", "refresh" } },
		{ name = "edit", ids = edits },
	}
end

---The field under the cursor first (its edit action, then its link and copy actions),
---then the record's actions in their usual groups.
---@param session AirtableSession
---@param ctx AirtableActionContext?
---@return HonchoItem[]
function M.buffer_items(session, ctx)
	local actions = M.buffer_actions(session, ctx)
	local items = {}
	local function take(id)
		if actions[id] then
			table.insert(items, actions[id])
			actions[id] = nil
		end
	end
	take("show_comment")
	local entry = view().field_at_cursor(session)
	if entry then
		take(M.edit_id(entry.field))
		take("open_link")
		take("open_pr")
		take("copy_field")
	end
	for _, group in ipairs(groups()) do
		local rest = {}
		for _, id in ipairs(group.ids) do
			if actions[id] then
				table.insert(rest, actions[id])
			end
		end
		if #rest > 0 then
			if #items > 0 then
				table.insert(items, honcho.separator(group.name))
			end
			vim.list_extend(items, rest)
		end
	end
	return items
end

local TITLE_WIDTH = 40

---The record's name (`buffer.name.field`), shortened: menus are as wide as their title.
---@param record AirtableRecord
---@return string
function M.menu_title(record)
	local title = M.title_of(record)
	if title == "" then
		return "Record"
	end
	if vim.fn.strchars(title) > TITLE_WIDTH then
		return vim.fn.strcharpart(title, 0, TITLE_WIDTH - 1) .. "…"
	end
	return title
end

---@param session AirtableSession
function M.open_buffer_menu(session)
	local origin = focus.capture()
	honcho.menu(M.menu_title(session.record), M.buffer_items(session, { origin = origin }), {
		border_color = config.options.menu.border_color,
		on_cancel = function()
			focus.restore(origin)
		end,
	})
end

---A centered float: the record buffer's keys, then the actions of the menu at the cursor.
---@param session AirtableSession
---@param origin AirtableFocus?
function M.open_help(session, origin)
	local lines = { "Keys" }
	for _, key in ipairs(require("airtable.keys").buffer_help(session)) do
		table.insert(lines, string.format("  %-10s %s", key[1], key[2]))
	end
	table.insert(lines, "")
	table.insert(lines, "<CR> menu")
	for _, item in ipairs(M.buffer_items(session, { origin = origin or focus.capture() })) do
		if item.action ~= false then
			table.insert(lines, "  " .. item.label .. (item.desc and ("  " .. item.desc) or ""))
		end
	end
	require("airtable.float").open({ title = "Airtable help", lines = lines, origin = origin })
end

return M
