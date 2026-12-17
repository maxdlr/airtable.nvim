--- Keys for the menu actions: the `keys` option (action id -> key) and `<Plug>` mappings.
--- Nothing is mapped by default.

local config = require("airtable.config")
local github = require("airtable.github")
local notify = require("airtable.notify")

local M = {}

---Actions of the record buffer's menu.
M.BUFFER_IDS = {
	"open_split",
	"browser",
	"copy_url",
	"comments",
	"show_comment",
	"refresh",
	"help",
	"fold",
	"raise",
	"lower",
	"open_link",
	"open_pr",
	"copy_field",
}

---Actions of the picker's menu.
M.PICKER_IDS = { "open", "open_split", "browser", "copy_url", "copy_urls", "comments" }

---Each editable field has an `edit:<field>` action.
---@param id string
---@return boolean
local function is_edit(id)
	return id:sub(1, 5) == "edit:"
end

---@param id string
---@return boolean
function M.is_buffer_id(id)
	return is_edit(id) or vim.tbl_contains(M.BUFFER_IDS, id)
end

---@param id string
---@return boolean
function M.is_picker_id(id)
	return is_edit(id) or vim.tbl_contains(M.PICKER_IDS, id)
end

---`<Plug>(airtable-open-split)`, `<Plug>(airtable-edit:Status)`.
---@param id string
---@return string
function M.plug(id)
	return "<Plug>(airtable-" .. (is_edit(id) and id or id:gsub("_", "-")) .. ")"
end

---Runs a buffer action on the record buffer the cursor is in.
---@param id string
function M.run_in_buffer(id)
	local view = require("airtable.view")
	local session = view.session(vim.api.nvim_get_current_buf())
	if not session then
		notify.notify("Not A Record", "this action works in an Airtable record buffer", vim.log.levels.INFO)
		return
	end
	if id == "fold" then
		view.toggle_fold(session)
		return
	end
	if id == "raise" or id == "lower" then
		view[id](session)
		return
	end
	local item = require("airtable.actions").buffer_actions(session)[id]
	if not item then
		notify.notify("Not Available", id .. " has nothing to act on here", vim.log.levels.INFO)
		return
	end
	item.action()
end

---(Re)defines the `<Plug>` mappings, one per action, the editable fields' included.
function M.define_plugs()
	local ids = vim.list_slice(M.BUFFER_IDS)
	for _, entry in ipairs(config.options.buffer.editable or {}) do
		table.insert(ids, "edit:" .. entry.field)
	end
	for _, id in ipairs(ids) do
		vim.keymap.set("n", M.plug(id), function()
			M.run_in_buffer(id)
		end, { desc = "Airtable: " .. id })
	end
end

---Maps the `keys` option in a record buffer.
---@param session AirtableSession
---@param buf integer? a pane's buffer, default the record buffer
function M.apply(session, buf)
	for id, lhs in pairs(config.options.keys) do
		if M.is_buffer_id(id) and type(lhs) == "string" and lhs ~= "" then
			vim.keymap.set("n", lhs, function()
				M.run_in_buffer(id)
			end, { buffer = buf or session.buf, desc = "Airtable: " .. id, nowait = true })
		end
	end
end

---@param session AirtableSession
---@return { [1]: string, [2]: string }[] key, what it does
function M.buffer_help(session)
	local rows = {
		{ "<CR>", "actions menu" },
		{ "?", "this help" },
		{ "q", "save and close the record" },
		{ "za", "fold or unfold the pane (in the comments: the comment)" },
		{ "=", "open the pane, then show it alone" },
		{ "-", "show the others again, then fold the pane" },
		{ "<C-h/j/k/l>", "go to the pane on the left, below, above, on the right" },
		{ "go", "open the URL under the cursor" },
		{ ":w", "save pending text edits now" },
	}
	if github.available() then
		table.insert(rows, { "K", "the PR under the cursor, in a float" })
		table.insert(rows, { "gb", "open the PR under the cursor in a buffer" })
	end
	local ids = vim.tbl_keys(config.options.keys)
	table.sort(ids)
	for _, id in ipairs(ids) do
		if M.is_buffer_id(id) and session.buf then
			table.insert(rows, { config.options.keys[id], id })
		end
	end
	return rows
end

return M
