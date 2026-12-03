local M = {}

---Replaces the previous loading toast instead of stacking, on notifiers that support it.
M.LOADING_ID = "airtable_loading"

---@param category string Short category shown in the title, e.g. "Config Error"
---@param message string
---@param level integer vim.log.levels.*
---@param opts table? Extra vim.notify options, e.g. `id` to replace a previous toast
function M.notify(category, message, level, opts)
	vim.notify(message, level, vim.tbl_extend("force", opts or {}, { title = "Airtable · " .. category }))
end

---@param err AirtableError
function M.error(err)
	M.notify(err.category, err.message, vim.log.levels.ERROR)
end

---@param message string
function M.loading(message)
	M.notify("Loading", message, vim.log.levels.INFO, { id = M.LOADING_ID })
end

return M
