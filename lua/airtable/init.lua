local config = require("airtable.config")

local M = {}

local HONCHO_API = 1

---@param opts AirtableConfig?
function M.setup(opts)
	local ok, honcho = pcall(require, "honcho")
	if not ok or honcho.api_version ~= HONCHO_API then
		require("airtable.notify").notify(
			"Missing Dependency",
			("honcho.nvim (API v%d) is required for menus: install maxdlr/honcho.nvim"):format(HONCHO_API),
			vim.log.levels.ERROR
		)
	end
	config.setup(opts)
end

---@return string[]
function M.picker_names()
	return config.picker_names()
end

---@param picker_name string?
function M.open(picker_name)
	local picker = config.get_picker(picker_name)
	if not picker then
		return
	end

	require("airtable.picker").pick(picker, function(callback)
		require("airtable.api").list_records(picker.formula, picker.sort, function(records, err)
			if err then
				callback(nil, err)
				return
			end
			callback(config.filter_records(records, picker), nil)
		end)
	end)
end

---The launcher: every picker (with its `icon`, `color`, `desc`), then Resume.
function M.menu()
	require("airtable.launcher").open()
end

function M.resume()
	local last_record_id = require("airtable.view").last_record_id()
	if last_record_id then
		require("airtable.view").open(last_record_id)
		return
	end
	M.open()
end

return M
