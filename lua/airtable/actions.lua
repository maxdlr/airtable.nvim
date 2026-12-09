local api = require("airtable.api")
local config = require("airtable.config")
local edit = require("airtable.edit")
local format = require("airtable.format")
local github = require("airtable.github")
local honcho = require("honcho")
local notify = require("airtable.notify")
local style = require("airtable.style")

local M = {}

-- airtable.view requires this module.
local function view()
	return require("airtable.view")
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

---@param text string
---@param what string shown in the toast
local function copy(text, what)
	vim.fn.setreg("+", text)
	notify.notify("Copied", what, vim.log.levels.INFO)
end

---What can be done with a record from anywhere, by id.
---@param record_id string
---@param after fun()? once a URL action is done (the picker refocuses)
---@return table<string, HonchoItem>
function M.record_actions(record_id, after)
	after = after or function() end
	return {
		browser = {
			icon = style.ICONS.browser,
			label = "Open in browser",
			color = style.MENU.browser,
			action = function()
				M.with_record_url(record_id, function(url)
					vim.ui.open(url)
					after()
				end)
			end,
		},
		copy_url = {
			icon = style.ICONS.copy,
			label = "Copy record URL",
			color = style.MENU.copy,
			action = function()
				M.with_record_url(record_id, function(url)
					copy(url, url)
					after()
				end)
			end,
		},
		comments = {
			icon = style.ICONS.comments,
			label = "Browse comments",
			color = style.MENU.navigate,
			action = function()
				require("airtable.comments").pick(record_id)
			end,
		},
	}
end

---@param field string
---@return string
function M.edit_id(field)
	return "edit:" .. field
end

---@param session AirtableSession
---@return table<string, HonchoItem>
local function buffer_actions(session)
	local actions = M.record_actions(session.record_id)
	actions.refresh = {
		icon = style.ICONS.refresh,
		label = "Refresh",
		color = style.MENU.muted,
		action = function()
			view().refresh(session)
		end,
	}
	for _, entry in ipairs(config.options.buffer.editable or {}) do
		actions[M.edit_id(entry.field)] = edit.item(entry, function()
			view().edit(session, entry)
		end)
	end
	return actions
end

---@return string[] ids in their usual order, by group
local function groups()
	local edits = vim.tbl_map(function(entry)
		return M.edit_id(entry.field)
	end, config.options.buffer.editable or {})
	return {
		{ name = "record", ids = { "browser", "copy_url", "comments", "refresh" } },
		{ name = "edit", ids = edits },
	}
end

---The field under the cursor: its edit action (moved from its group), then opening a
---link in it (a GitHub PR also in prs.nvim) and copying its value.
---@param session AirtableSession
---@param actions table<string, HonchoItem> taken from as they're used
---@return HonchoItem[]
local function field_items(session, actions)
	local entry = view().field_at_cursor(session)
	if not entry then
		return {}
	end
	local items = {}
	local edit_id = M.edit_id(entry.field)
	if actions[edit_id] then
		table.insert(items, actions[edit_id])
		actions[edit_id] = nil
	end
	local text = format.display(session.record.fields[entry.field], entry.date_format, "datetime")
	local url = text:match("https?://[^%s%)%]>\"']+")
	if url then
		table.insert(items, {
			icon = style.ICONS.link,
			label = "Open link",
			color = style.MENU.browser,
			desc = url,
			action = function()
				vim.ui.open(url)
			end,
		})
		local repo, number = github.parse(url)
		if repo then
			table.insert(items, {
				icon = style.ICONS.pull_request,
				label = "Open PR in a buffer",
				color = style.MENU.navigate,
				desc = string.format("%s#%d", repo, number),
				action = function()
					github.open(repo, number)
				end,
			})
		end
	end
	if text ~= "" then
		table.insert(items, {
			icon = style.ICONS.copy,
			label = "Copy " .. entry.field,
			color = style.MENU.copy,
			action = function()
				copy(text, entry.field .. " copied")
			end,
		})
	end
	return items
end

---The field under the cursor first, then the record's actions in their usual groups.
---@param session AirtableSession
---@return HonchoItem[]
function M.buffer_items(session)
	local actions = buffer_actions(session)
	local items = field_items(session, actions)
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
	local title = format.field(record.fields[(config.options.buffer.name or {}).field or ""]):gsub("\n", " ")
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
	honcho.menu(M.menu_title(session.record), M.buffer_items(session), { border_color = config.options.menu.border_color })
end

return M
