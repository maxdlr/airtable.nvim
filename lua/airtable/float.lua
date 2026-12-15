--- A centered, read-only float for information (help, comments): `q` and `<Esc>` close
--- it and the cursor goes back where it was. Built on honcho.float; this adds the footer,
--- the cursor row, line highlights and a picker's own way back.

local config = require("airtable.config")
local honcho = require("honcho")

local M = {}

---@class AirtableFloatOpts
---@field title string
---@field lines string[]
---@field footer string?
---@field highlights { line: integer, col: integer, opts: table }[]? extmarks, 0-based lines
---@field keys table<string, fun(float: AirtableFloat)>? extra normal-mode keys
---@field cursor integer? first row (1-based) to put the cursor on
---@field origin AirtableFocus? where `q` goes back to. Default: where the float opened from.

---@class AirtableFloat
---@field buf integer
---@field win integer
---@field close fun()

M.NAMESPACE = vim.api.nvim_create_namespace("airtable_float")

---@param opts AirtableFloatOpts
---@return AirtableFloat
function M.open(opts)
	local custom = opts.origin and opts.origin.restore
	local handle = honcho.float(opts.title, opts.lines, {
		border_color = config.options.menu.border_color,
		filetype = "airtable_float",
		keys = opts.keys,
		on_close = custom and function()
			opts.origin.restore()
		end or nil,
	})
	vim.api.nvim_win_set_config(handle.win, {
		footer = " " .. (opts.footer or "q close") .. " ",
		footer_pos = "right",
	})
	vim.wo[handle.win].cursorline = opts.cursor ~= nil
	for _, mark in ipairs(opts.highlights or {}) do
		pcall(vim.api.nvim_buf_set_extmark, handle.buf, M.NAMESPACE, mark.line, mark.col, mark.opts)
	end
	if opts.cursor then
		pcall(vim.api.nvim_win_set_cursor, handle.win, { opts.cursor, 0 })
	end
	return handle
end

return M
