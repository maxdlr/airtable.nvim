--- A read-only float of a record near the cursor, for other plugins (`hover_record`).
--- Async: the record and the table schema load in the background, a loading line shows
--- meanwhile. Records are cached for a minute.

local api = require("airtable.api")
local link = require("airtable.link")
local notify = require("airtable.notify")
local render = require("airtable.render")

local M = {}

local FOCUS_ID = "airtable_hover"
local CACHE_MS = 60000
local MAX_LINES = 16
local MAX_WIDTH = 80
local NS = vim.api.nvim_create_namespace("airtable_hover")

---@type table<string, { record: AirtableRecord, schema: table<string, AirtableFieldInfo>?, at: integer }>
local cache = {}
---@type table<string, boolean>
local loading = {}

---@param lines string[]
---@param extmarks { line: integer, col: integer, opts: table }[]
---@return integer
local function display_width(lines, extmarks)
	local widths = vim.tbl_map(vim.fn.strdisplaywidth, lines)
	for _, mark in ipairs(extmarks) do
		if mark.opts.virt_text then
			local row = mark.line + 1
			local extra = 0
			for _, chunk in ipairs(mark.opts.virt_text) do
				extra = extra + vim.fn.strdisplaywidth(chunk[1])
			end
			widths[row] = math.max(widths[row] or 0, mark.opts.virt_text_pos == "inline" and widths[row] + extra or extra)
		end
	end
	return math.max(1, unpack(widths))
end

---The record as the picker preview renders it, without the blank rows at the end and cut to
---`MAX_LINES` rows.
---@param record AirtableRecord
---@param schema table<string, AirtableFieldInfo>?
---@return string[] lines
---@return { line: integer, col: integer, opts: table }[] extmarks
function M.layout(record, schema)
	local layout = render.layout(record, { skip_missing = true, schema = schema })
	local lines = layout.lines
	while lines[#lines] == "" do
		table.remove(lines)
	end
	local cut = #lines > MAX_LINES
	if cut then
		lines = vim.list_slice(lines, 1, MAX_LINES)
		while lines[#lines] == "" do
			table.remove(lines)
		end
		table.insert(lines, "…")
	end
	local extmarks = vim.tbl_filter(function(mark)
		return mark.line < #lines - (cut and 1 or 0)
	end, layout.extmarks)
	return lines, extmarks
end

---@param lines string[]
---@param extmarks table[]?
---@param focus boolean
---@return integer buf
---@return integer win
local function open_float(lines, extmarks, focus)
	local opts = { focus_id = FOCUS_ID, focus = focus, border = "rounded" }
	if extmarks then
		opts.width = math.min(display_width(lines, extmarks), MAX_WIDTH, vim.o.columns - 4)
		opts.max_height = MAX_LINES + 2
	end
	local buf, win = vim.lsp.util.open_floating_preview(lines, "markdown", opts)
	if extmarks and #vim.api.nvim_buf_get_extmarks(buf, NS, 0, -1, { limit = 1 }) == 0 then
		render.apply_extmarks(buf, NS, extmarks)
	end
	return buf, win
end

---@param record_id string
---@param on_done fun(entry: table?, err: AirtableError?)
local function fetch(record_id, on_done)
	local record, schema, err
	local pending = 2
	local function finish()
		pending = pending - 1
		if pending > 0 then
			return
		end
		if err then
			return on_done(nil, err)
		end
		on_done({ record = record, schema = schema, at = vim.uv.now() }, nil)
	end
	api.get_record(record_id, function(result, e)
		record, err = result, e
		finish()
	end)
	--- The schema only colors the pills: a failure there is not worth an error.
	api.get_fields(function(fields)
		schema = fields
		finish()
	end)
end

---Shows the record under the cursor's float. A call while it is shown focuses it, like a
---second `K`. Closes on `q`, `<Esc>` or when the cursor moves away.
---@param id_or_url string a record id (`rec…`) or a record URL
---@param opts table? reserved
function M.show(id_or_url, opts)
	local _ = opts
	local record_id = link.resolve(id_or_url)
	if not record_id then
		notify.notify("No Record", string.format('"%s" is not a record id or URL', tostring(id_or_url)), vim.log.levels.ERROR)
		return
	end
	local cached = cache[record_id]
	if cached and vim.uv.now() - cached.at < CACHE_MS then
		local lines, extmarks = M.layout(cached.record, cached.schema)
		open_float(lines, extmarks, true)
		return
	end
	if loading[record_id] then
		return
	end
	loading[record_id] = true
	local origin = { buf = vim.api.nvim_get_current_buf(), cursor = vim.api.nvim_win_get_cursor(0) }
	local _, loading_win = open_float({ "Loading " .. record_id .. "…" }, nil, false)
	fetch(record_id, function(entry, err)
		loading[record_id] = nil
		if err then
			if vim.api.nvim_win_is_valid(loading_win) then
				pcall(vim.api.nvim_win_close, loading_win, true)
			end
			notify.error(err)
			return
		end
		cache[record_id] = entry
		local still_there = vim.api.nvim_get_current_buf() == origin.buf
			and vim.deep_equal(vim.api.nvim_win_get_cursor(0), origin.cursor)
		if still_there then
			local lines, extmarks = M.layout(entry.record, entry.schema)
			open_float(lines, extmarks, false)
		end
	end)
end

---Test hook.
function M._reset()
	cache, loading = {}, {}
end

return M
