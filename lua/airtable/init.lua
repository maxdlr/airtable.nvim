local config = require("airtable.config")
local link = require("airtable.link")
local notify = require("airtable.notify")

local M = {}

local HONCHO_API = 1

---@param opts AirtableConfig?
function M.setup(opts)
	local ok, honcho = pcall(require, "honcho")
	if not ok or honcho.api_version ~= HONCHO_API or not (honcho.has and honcho.has("float") and honcho.has("focus")) then
		notify.notify(
			"Missing Dependency",
			("honcho.nvim (API v%d with focus and float) is required for menus: update maxdlr/honcho.nvim"):format(HONCHO_API),
			vim.log.levels.ERROR
		)
	end
	config.setup(opts)
	require("airtable.keys").define_plugs()
end

---@return string[]
function M.picker_names()
	return config.picker_names()
end

---@param picker AirtablePicker
---@return fun(callback: fun(records: AirtableRecord[]?, err: AirtableError?))
local function fetcher(picker)
	return function(callback)
		require("airtable.api").list_records(picker.formula, picker.sort, function(records, err)
			if err then
				callback(nil, err)
				return
			end
			callback(config.filter_records(records, picker), nil)
		end)
	end
end

---@param picker_name string?
function M.open(picker_name)
	local picker = config.get_picker(picker_name)
	if not picker then
		return
	end
	require("airtable.picker").pick(picker, fetcher(picker))
end

---The record id in a record URL (`https://airtable.com/app…/tbl…/rec…`), else nil.
---@param url string
---@return string?
function M.parse_record_url(url)
	return link.parse_url(url)
end

---Opens a record in a buffer. A record already shown in a window of this tab page is
---focused instead of replaced.
---@param id_or_url string a record id (`rec…`) or a record URL
---@param opts { split: boolean? }? split: in a vertical split to the right
function M.open_record(id_or_url, opts)
	local record_id = link.resolve(id_or_url)
	if not record_id then
		notify.notify("No Record", string.format('"%s" is not a record id or URL', tostring(id_or_url)), vim.log.levels.ERROR)
		return
	end
	require("airtable.view").open(record_id, { split = opts and opts.split })
end

---Shows a record in a read-only float near the cursor, as the picker preview renders it.
---Loads in the background (a loading line shows meanwhile) and never blocks. `q`, `<Esc>`
---or moving the cursor away closes it; calling it again while shown focuses the float.
---@param id_or_url string a record id (`rec…`) or a record URL
---@param opts table? reserved
function M.hover_record(id_or_url, opts)
	require("airtable.hover").show(id_or_url, opts)
end

---Opens a picker; choosing a record calls `on_pick(record_id, url)` instead of showing
---the action menu. Pasting a record URL or id in the search picks that record.
---@param opts { picker: string? }? picker: a picker name, default: `default_filter`
---@param on_pick fun(record_id: string, url: string)
function M.pick_record(opts, on_pick)
	local picker = config.get_picker(opts and opts.picker)
	if not picker then
		return
	end
	require("airtable.picker").pick(picker, fetcher(picker), { on_pick = on_pick })
end

function M.resume()
	local last_record_id = require("airtable.view").last_record_id()
	if last_record_id then
		require("airtable.view").open(last_record_id)
		return
	end
	M.open()
end

---The launcher: every picker (with its `icon`, `color`, `desc`), then Resume.
function M.menu()
	require("airtable.launcher").open()
end

return M
