--- A floating buffer to write a field's value in. <C-CR> saves, `q` closes. Closing
--- unsaved keeps the text as a draft, reopened by the next compose with the same key,
--- until it's saved.

local config = require("airtable.config")
local focus = require("airtable.focus")
local notify = require("airtable.notify")
local ui = require("airtable.ui")

local M = {}

M.SAVE_KEY = "<C-CR>"

---@type table<string, string[]> key -> unsaved text
local drafts = {}
---@type table<string, integer> key -> window of a compose already open
local open_windows = {}

---@class AirtableComposeOpts
---@field key string identifies the draft
---@field title string
---@field origin AirtableFocus? where the cursor goes back to on close. Default: where it opened from.
---@field lines string[] initial text, when there's no draft
---@field save fun(text: string, done: fun(ok: boolean)) `done(true)` closes the compose

---@param opts AirtableComposeOpts
function M.open(opts)
	local existing = open_windows[opts.key]
	if existing and vim.api.nvim_win_is_valid(existing) then
		vim.api.nvim_set_current_win(existing)
		return
	end

	local origin = opts.origin or focus.capture()
	local lines = drafts[opts.key] or opts.lines
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].filetype = "markdown"

	local width = math.min(80, vim.o.columns - 8)
	local height = math.min(math.max(6, #lines + 4), math.floor(vim.o.lines * 0.5))
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = math.floor((vim.o.lines - height) / 2) - 1,
		col = math.floor((vim.o.columns - width) / 2),
		border = "rounded",
		title = " " .. opts.title .. " ",
		footer = string.format(" %s save · q cancel ", M.SAVE_KEY),
		footer_pos = "right",
	})
	open_windows[opts.key] = win
	local hl = ui.fg(config.options.menu.border_color)
	vim.wo[win].winhighlight = string.format("FloatBorder:%s,FloatTitle:%s,FloatFooter:%s", hl, hl, hl)
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true

	local function close()
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
		focus.restore(origin)
	end

	local saving = false
	local function save()
		if saving or not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):gsub("%s+$", "")
		saving = true
		notify.notify("Saving", opts.title, vim.log.levels.INFO, { id = notify.LOADING_ID })
		opts.save(text, function(ok)
			saving = false
			if ok then
				drafts[opts.key] = nil
				close()
			end
		end)
	end

	local function map(mode, lhs, rhs, desc)
		vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc, nowait = true })
	end
	map({ "n", "i" }, M.SAVE_KEY, function()
		vim.cmd("stopinsert")
		save()
	end, "Save")
	map("n", "q", close, "Close, keeping the draft")

	local group = vim.api.nvim_create_augroup("airtable_compose_" .. buf, { clear = true })
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		group = group,
		buffer = buf,
		callback = function()
			drafts[opts.key] = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			if open_windows[opts.key] == win then
				open_windows[opts.key] = nil
			end
			pcall(vim.api.nvim_del_augroup_by_id, group)
		end,
	})

	local last = vim.api.nvim_buf_line_count(buf)
	vim.api.nvim_win_set_cursor(win, { last, #vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] })
	if vim.api.nvim_get_mode().mode:sub(1, 1) ~= "i" then
		vim.cmd("startinsert!")
	end
end

function M._reset()
	drafts = {}
	open_windows = {}
end

return M
