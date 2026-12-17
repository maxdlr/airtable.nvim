--- Markdown task lists in a pane: `- [ ]` and `- [x]` are drawn as ☐ and ☑ (the text is
--- untouched, and shows as typed in Insert mode), and the pane's title counts them.

local style = require("airtable.style")

local M = {}

M.NS = vim.api.nvim_create_namespace("airtable_todo")

---`- [ ]`, `* [x]`: five cells from the bullet.
local WIDTH = 5

---@param lines string[]
---@return { row: integer, col: integer, done: boolean }[]
function M.scan(lines)
	local items = {}
	for i, line in ipairs(lines) do
		local indent, mark = line:match("^(%s*)[-*] %[([ xX])%]")
		if indent then
			table.insert(items, { row = i - 1, col = #indent, done = mark ~= " " })
		end
	end
	return items
end

---@param items { done: boolean }[]
---@return string? "2/5", nil when there is no task
function M.count(items)
	if #items == 0 then
		return nil
	end
	local done = 0
	for _, item in ipairs(items) do
		done = done + (item.done and 1 or 0)
	end
	return string.format("%d/%d", done, #items)
end

---Draws the tasks of a buffer. Cheap enough to run after every change.
---@param buf integer
---@return string? count "2/5", nil when there is no task
function M.decorate(buf)
	vim.api.nvim_buf_clear_namespace(buf, M.NS, 0, -1)
	local items = M.scan(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	for _, item in ipairs(items) do
		pcall(vim.api.nvim_buf_set_extmark, buf, M.NS, item.row, item.col, {
			end_col = item.col + WIDTH,
			conceal = item.done and style.ICONS.todo_done or style.ICONS.todo_open,
			hl_group = item.done and "AirtableDone" or nil,
		})
	end
	return M.count(items)
end

return M
