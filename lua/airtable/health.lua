local M = {}

---@alias AirtableHealthStatus "ok"|"warn"|"error"|"info"

---@class AirtableHealthItem
---@field status AirtableHealthStatus
---@field message string

M.has_module = function(name)
	return (pcall(require, name))
end
M.executable = vim.fn.executable
M.getenv = os.getenv

---@param items AirtableHealthItem[]
---@param status AirtableHealthStatus
---@param message string
local function add(items, status, message)
	table.insert(items, { status = status, message = message })
end

---@param items AirtableHealthItem[]
local function check_neovim(items)
	if vim.fn.has("nvim-0.10") == 1 then
		local v = vim.version()
		add(items, "ok", string.format("Neovim %d.%d.%d (>= 0.10 required)", v.major, v.minor, v.patch))
	else
		add(items, "error", "Neovim >= 0.10 is required")
	end
end

---@param items AirtableHealthItem[]
local function check_dependencies(items)
	if M.has_module("plenary.curl") then
		add(items, "ok", "plenary.nvim found")
	else
		add(items, "error", "plenary.nvim not found (required for HTTP requests)")
	end
	if M.executable("curl") == 1 then
		add(items, "ok", "`curl` found in PATH")
	else
		add(items, "error", "`curl` not found in PATH (plenary.nvim runs it for every request)")
	end
	if M.has_module("snacks") then
		add(items, "ok", "snacks.nvim found")
	else
		add(items, "error", "snacks.nvim not found (required for pickers)")
	end
	local has_honcho, honcho = pcall(require, "honcho")
	if not has_honcho then
		add(items, "error", "honcho.nvim not found (required for menus): install maxdlr/honcho.nvim")
	elseif honcho.api_version ~= 1 then
		add(items, "error", "honcho.nvim API v1 is required, found v" .. tostring(honcho.api_version))
	elseif not (honcho.has and honcho.has("focus") and honcho.has("float")) then
		add(items, "error", "honcho.nvim is too old: update it (the focus and float parts are required)")
	else
		add(items, "ok", "honcho.nvim found (API v1, focus and float)")
	end
	if vim.fn.has("nvim-0.11") == 1 and M.has_module("legolar.layout") then
		add(items, "ok", "legolar.nvim found (optional: does the arithmetic of the record's pane layout)")
	else
		add(items, "info", "legolar.nvim not found, or Neovim < 0.11 (optional: the built-in pane layout is used)")
	end
	if M.has_module("prs.hover") then
		add(items, "ok", "prs.nvim found (optional: GitHub PR links in records)")
	else
		add(items, "info", "prs.nvim not found (optional: GitHub PR links in records)")
	end
end

---@param items AirtableHealthItem[]
---@param options AirtableConfig
local function check_token(items, options)
	local name = options.token_env
	if type(name) ~= "string" or name == "" then
		add(items, "error", "`token_env` must be the name of an environment variable")
		return
	end
	local value = M.getenv(name)
	if value and value ~= "" then
		add(items, "ok", string.format("environment variable %s is set", name))
	else
		add(items, "error", string.format("environment variable %s is not set (Airtable token)", name))
	end
end

---@param items AirtableHealthItem[]
---@param options AirtableConfig
local function check_config(items, options)
	local valid = true
	local function problem(message)
		valid = false
		add(items, "error", message)
	end
	if options.base_id == "" then
		problem("`base_id` is not set: call require(\"airtable\").setup({ base_id = ... })")
	end
	if options.table_name == "" then
		problem("`table_name` is not set")
	end
	if #options.pickers == 0 then
		problem("no pickers configured")
	end
	local default_found = false
	for _, picker in ipairs(options.pickers) do
		default_found = default_found or picker.name == options.default_filter
		if not picker.result_line or #picker.result_line == 0 then
			problem(string.format("picker %q has no `result_line`", tostring(picker.name)))
		end
	end
	if #options.pickers > 0 and not default_found then
		problem(string.format("`default_filter` %q matches no picker", tostring(options.default_filter)))
	end
	for _, editable in ipairs(options.buffer.editable or {}) do
		if editable.type ~= "select" and editable.type ~= "text" then
			problem(string.format("`buffer.editable` entry %q needs type \"select\" or \"text\"", tostring(editable.field)))
		end
	end
	if valid then
		add(items, "ok", "configuration is valid")
	end
	local shown = {}
	for _, entry in ipairs(options.buffer.fields or {}) do
		shown[entry.field] = true
	end
	for _, editable in ipairs(options.buffer.editable or {}) do
		if type(editable.field) == "string" and not shown[editable.field] then
			add(
				items,
				"warn",
				string.format(
					"`buffer.editable` field %q is not in `buffer.fields`: no pane of the record shows it, it can only be edited from the <CR> menu. Add it to `buffer.fields` (and to a pane of `buffer.layout`).",
					editable.field
				)
			)
		end
	end
	if options.buffer.editable and #options.buffer.editable > 0 then
		add(items, "info", "buffer.editable is set: the token also needs the data.records:write scope")
	end
end

---@return AirtableHealthItem[]
function M.collect()
	local items = {}
	local options = require("airtable.config").options
	check_neovim(items)
	check_dependencies(items)
	check_token(items, options)
	check_config(items, options)
	return items
end

function M.check()
	vim.health.start("airtable")
	for _, item in ipairs(M.collect()) do
		vim.health[item.status](item.message)
	end
end

return M
