local M = {}

M.FIELDS = {
	{ key = "title", field = "Title" },
	{ key = "status", field = "Status" },
	{ key = "description", field = "Description" },
	{ key = "pr_link", field = "PR link" },
	{ key = "estimate", field = "Estimate" },
	{ key = "notes", field = "Notes" },
}

M.FIELD_TYPES = {
	Title = "singleLineText",
	Status = "singleSelect",
	Description = "multilineText",
	["PR link"] = "url",
	Estimate = "number",
	Notes = "multilineText",
}

---@param types table<string, string> field name -> Airtable type
---@return table<string, AirtableFieldInfo>
function M.schema(types)
	local schema = {}
	for name, field_type in pairs(types) do
		schema[name] = { type = field_type }
	end
	return schema
end

M.SCHEMA = M.schema(M.FIELD_TYPES)
M.SCHEMA.Status.choices = {
	{ name = "Todo", color = "redBright" },
	{ name = "Doing", color = "yellowBright" },
	{ name = "Done", color = "greenBright" },
}

--- Silences toasts and records them instead.
function M.capture_notifications()
	local notified = {}
	local original = vim.notify
	vim.notify = function(message, level, opts)
		table.insert(notified, { message = message, level = level, title = opts and opts.title })
	end
	return notified, function()
		vim.notify = original
	end
end

---@param overrides table?
function M.setup(overrides)
	require("airtable.config").setup(vim.tbl_deep_extend("force", {
		base_id = "appTEST",
		table_name = "Tickets",
		buffer = {
			fields = vim.deepcopy(M.FIELDS),
			editable = {
				{ field = "Title", type = "text" },
				{ field = "Status", type = "select" },
				{ field = "Description", type = "text" },
				{ field = "PR link", type = "text" },
				{ field = "Estimate", type = "text" },
			},
			autosave = { enabled = true, debounce_ms = 20 },
		},
	}, overrides or {}))
end

function M.record(fields, id)
	return { id = id or "recTEST1", createdTime = "2026-01-01T00:00:00.000Z", fields = fields }
end

--- Replaces module functions for the duration of a test; call the result to restore.
---@param mod table
---@param replacements table<string, function>
function M.stub(mod, replacements)
	local originals = {}
	for name, fn in pairs(replacements) do
		originals[name] = mod[name]
		mod[name] = fn
	end
	return function()
		for name, fn in pairs(originals) do
			mod[name] = fn
		end
	end
end

---@param lines string[]
---@param text string
---@return integer? row 0-based, of the first line containing `text`
function M.find_row(lines, text)
	for i, line in ipairs(lines) do
		if line:find(text, 1, true) then
			return i - 1
		end
	end
end

--- Empties the fake clipboard (see tests/minimal_init.lua) and reads it: `.text` is
--- what was copied to the `+` register.
---@return { text: string? } clipboard, restore: fun()
function M.capture_clipboard()
	_G.AIRTABLE_TEST_CLIPBOARD = { lines = {}, regtype = "v" }
	local clipboard = setmetatable({}, {
		__index = function(_, key)
			if key == "text" then
				local lines = _G.AIRTABLE_TEST_CLIPBOARD.lines
				return #lines > 0 and table.concat(lines, "\n") or nil
			end
		end,
	})
	return clipboard, function()
		_G.AIRTABLE_TEST_CLIPBOARD = { lines = {}, regtype = "v" }
	end
end

--- A headless script never enters Insert mode (that needs the main loop): fakes the mode
--- Neovim reports and records the commands that would start or stop Insert mode.
---@param mode string? the mode to report ("i" by default)
---@return { calls: string[], set: fun(mode: string), restore: fun() }
function M.fake_mode(mode)
	local fake = { calls = {} }
	local current = mode or "i"
	local original_get_mode, original_cmd = vim.api.nvim_get_mode, vim.cmd
	vim.api.nvim_get_mode = function()
		return { mode = current, blocking = false }
	end
	local function record(command)
		table.insert(fake.calls, command)
		current = command == "stopinsert" and "n" or "i"
	end
	vim.cmd = setmetatable({}, {
		--- honcho.focus calls `vim.cmd.stopinsert()`, the plugin's code `vim.cmd("stopinsert")`.
		__index = function(_, name)
			if name == "stopinsert" then
				return function()
					record("stopinsert")
				end
			end
			return original_cmd[name]
		end,
		__call = function(_, command, ...)
			if command == "startinsert" or command == "startinsert!" or command == "stopinsert" then
				record(command)
				return
			end
			return original_cmd(command, ...)
		end,
	})
	function fake.set(new_mode)
		current = new_mode
	end
	function fake.restore()
		vim.api.nvim_get_mode = original_get_mode
		vim.cmd = original_cmd
	end
	return fake
end

---@param condition fun(): boolean
function M.wait_for(condition, timeout)
	return vim.wait(timeout or 1000, condition, 5)
end

return M
