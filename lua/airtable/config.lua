---@class AirtableFilterCondition
---@field field string
---@field value string|string[] "any of these" (OR) if a list
---@field only boolean? Exact match instead of the default contains/FIND match
---@field by 'email'? Match a collaborator field's exact email instead of its display
---  name. Airtable's formulas can't see emails, so this one is applied after fetching.

---@class AirtableSort
---@field field string
---@field order 'asc'|'desc'?

---@class AirtableResultSectionColorRule
---@field value string
---@field color string

---@class AirtableResultSection
---@field field string
---@field hl string|AirtableResultSectionColorRule[]|nil Group name, hex color, or
---  per-value color rules. Defaults by position if omitted.
---@field date_format AirtableDateFormat?

---@class AirtablePrefixIcon
---@field icon string
---@field color string?

---@class AirtablePicker
---@field name string
---@field filters AirtableFilterCondition[]? AND-ed. Omit to list all records.
---@field sort AirtableSort?
---@field result_line AirtableResultSection[]
---@field result_line_prefix {[1]: string|AirtablePrefixIcon, [2]: AirtableFilterCondition}[]?
---  First matching condition's icon is prepended to the result line.
---@field icon string? In the launcher menu (`require("airtable").menu()`)
---@field color string? Hex color of its launcher row
---@field desc string? Dimmed after its name in the launcher

---@class AirtableEditableField
---@field field string Must match a `buffer.fields` entry's `field`
---@field type 'select'|'text' `text`: edited directly in the record buffer and
---  autosaved. `select`: picked from the field's choices in a picker.
---@field name string? Menu label (default: "Edit <field>")

---@class AirtableAutosave
---@field enabled boolean? Default: true. When false, edits are only saved on `:w`.
---@field debounce_ms integer? Delay after the last keystroke before saving. Default: 1000

---@class AirtableBufferField
---@field key string Drives default styling (see `airtable.style.classify`).
---  `"title"` (any case) is special: rendered as the H1 heading.
---@field field string
---@field date_format AirtableDateFormat?

---@class AirtableBufferStyle
---@field section_border_character string? Left border character for plain-style
---  sections (heading + body). Default: "▌"
---@field editable_section_border_color string? Hex color for the left border of
---  plain-style sections that are in `buffer.editable`. Default: "#FFA500" (orange)

---@class AirtableBufferConfig
---@field name { field: string }? Buffer name is "Airtable: <field value>" (default: "Airtable: <Title>")
---@field fields AirtableBufferField[] Rendered in this order (except `title`)
---@field editable AirtableEditableField[]? Write operation — only these fields are editable
---@field style AirtableBufferStyle?
---@field autosave AirtableAutosave?
---@field layout AirtableLayoutPane[]? The record view's panes, in order. Default: built
---  from the fields (editable or not, short or long), the comments last.
---@field stack_below integer? Window width under which the panes are in one column. Default: 100
---@field wide_from integer? Window width from which they are in three columns, else two. Default: 170
---@field header AirtableHeaderConfig? What the header shows under the title. Default:
---  derived from the fields present, by the words in their keys.

---@class AirtableHeaderConfig
---@field chip string? Airtable field name drawn as the status chip
---@field cues string[]? Airtable field names drawn after it, in order

---@class AirtableLayoutPane
---@field title string?
---@field fields string[]? Airtable field names, each in `buffer.fields` and in one pane only
---@field width 'full'|'half'? Kept for older configs: the panes flow into columns by order, whatever their width.
---@field comments boolean? The comments pane (title optional)

---@class AirtableDateFormats
---@field datetime string? Placeholders: {DD} {MM} {YYYY} {HH} {mm}
---@field date string?
---@field time string?
---@field short_date string? Used when the date's year matches the current year.
---  Default: "{DD}/{MM}"
---@field short_date_with_year string? Used when the date's year differs from the
---  current year. Default: "{DD}/{MM}/{YYYY}"

---@alias AirtableCopyFormat 'url'|'markdown'|'title_url'

---@class AirtableConfig
---@field copy_format AirtableCopyFormat What "Copy record URL" copies: the URL, `[title](url)`
---  or `title — url`. The title is the `buffer.name.field` value.
---@field keys table<string, string> Action id -> key. Unmapped by default; see README.
---@field token_env string Env var name holding the Airtable token
---@field base_id string
---@field table_name string
---@field buffer AirtableBufferConfig
---@field pickers AirtablePicker[]
---@field default_filter string Picker opened by `open()` with no argument
---@field page_size integer
---@field date_formats AirtableDateFormats?
---@field menu { border_color: string? }?

local M = {}

local notify = require("airtable.notify").notify

---@type AirtableConfig
local defaults = {
	copy_format = "url",
	keys = {},
	token_env = "AIRTABLE_TOKEN",
	base_id = "",
	table_name = "",
	buffer = {
		name = { field = "Title" },
		fields = {
			{ key = "title", field = "Title" },
			{ key = "status", field = "Status" },
			{ key = "description", field = "Description" },
		},
		autosave = { enabled = true, debounce_ms = 1000 },
		stack_below = 100,
		wide_from = 170,
	},
	pickers = {
		{
			name = "All records",
			result_line = { { field = "Status" }, { field = "Title" }, { field = "Description" } },
		},
	},
	default_filter = "All records",
	page_size = 20,
	menu = { border_color = "#FCB400" },
}

---@type AirtableConfig
M.options = vim.deepcopy(defaults)

local function escape_formula_string(value)
	return (value:gsub("'", "\\'"))
end

--- Default: FIND/ARRAYJOIN so this works on both plain and array-shaped fields.
--- only=true: exact `=` match instead.
local function single_match_formula(field, value, only)
	local escaped = escape_formula_string(tostring(value))
	if only then
		return string.format("{%s} = '%s'", field, escaped)
	end
	return string.format("FIND('%s', ARRAYJOIN({%s})) > 0", escaped, field)
end

local function condition_formula(condition)
	if type(condition.value) == "table" then
		local alternatives = vim.tbl_map(function(v)
			return single_match_formula(condition.field, v, condition.only)
		end, condition.value)
		return string.format("OR(%s)", table.concat(alternatives, ", "))
	end
	return single_match_formula(condition.field, condition.value, condition.only)
end

--- by = 'email' conditions can't be turned into a formula (Airtable's formula engine
--- can't see a collaborator's email) — they're applied client-side, see M.filter_records.
local function formula_eligible(condition)
	return condition.by ~= "email"
end

local function build_formula(picker)
	local filters = vim.tbl_filter(formula_eligible, picker.filters or {})
	if #filters == 0 then
		return nil
	end
	if #filters == 1 then
		return condition_formula(filters[1])
	end
	local parts = vim.tbl_map(condition_formula, filters)
	return string.format("AND(%s)", table.concat(parts, ", "))
end

--- Mirrors condition_formula's semantics so client-side matching (result_line_prefix)
--- behaves the same as the server-side formula.
local function value_matches(actual_text, expected, only)
	expected = tostring(expected)
	if only then
		return actual_text == expected
	end
	return actual_text:find(expected, 1, true) ~= nil
end

--- Extracts the email(s) from a raw collaborator field value: {id,email,name} (single)
--- or an array of those. Always an exact match — "contains" doesn't make sense for emails.
local function emails_from_field(raw_value)
	if type(raw_value) ~= "table" then
		return {}
	end
	if raw_value.email then
		return { raw_value.email }
	end
	local emails = {}
	for _, item in ipairs(raw_value) do
		if type(item) == "table" and item.email then
			table.insert(emails, item.email)
		end
	end
	return emails
end

local function email_matches(raw_value, expected)
	for _, email in ipairs(emails_from_field(raw_value)) do
		if email == expected then
			return true
		end
	end
	return false
end

function M.matches_condition(record, condition)
	if condition.by == "email" then
		local raw_value = record.fields[condition.field]
		if type(condition.value) == "table" then
			for _, v in ipairs(condition.value) do
				if email_matches(raw_value, v) then
					return true
				end
			end
			return false
		end
		return email_matches(raw_value, condition.value)
	end

	--- Required here: airtable.format requires this module.
	local actual_text = require("airtable.format").field(record.fields[condition.field])

	if type(condition.value) == "table" then
		for _, v in ipairs(condition.value) do
			if value_matches(actual_text, v, condition.only) then
				return true
			end
		end
		return false
	end
	return value_matches(actual_text, condition.value, condition.only)
end

--- Applies a picker's by='email' filter conditions to an already-fetched records list
--- (the only conditions not already covered by the API-side formula). AND-ed together,
--- same as the formula, so combining an email filter with a regular one narrows results.
---@param records AirtableRecord[]
---@param picker AirtablePicker
---@return AirtableRecord[]
function M.filter_records(records, picker)
	local email_conditions = vim.tbl_filter(function(c)
		return c.by == "email"
	end, picker.filters or {})
	if #email_conditions == 0 then
		return records
	end

	return vim.tbl_filter(function(record)
		for _, condition in ipairs(email_conditions) do
			if not M.matches_condition(record, condition) then
				return false
			end
		end
		return true
	end, records)
end

function M.resolve_prefix_icon(record, picker)
	if not picker.result_line_prefix then
		return ""
	end
	for _, rule in ipairs(picker.result_line_prefix) do
		local icon, condition = rule[1], rule[2]
		if M.matches_condition(record, condition) then
			return icon
		end
	end
	return ""
end

M.COPY_FORMATS = { "url", "markdown", "title_url" }

local DATE_FORMATS = { "datetime", "date", "time", "short_date", "relative" }

---@param where string
---@param date_format any
local function check_date_format(where, date_format)
	if date_format and not vim.tbl_contains(DATE_FORMATS, date_format) then
		notify(
			"Config Error",
			string.format(
				'%s has invalid date_format "%s" (expected one of: %s)',
				where,
				tostring(date_format),
				table.concat(DATE_FORMATS, ", ")
			),
			vim.log.levels.ERROR
		)
	end
end

--- Warns about `buffer.layout` entries the record view skips: unknown fields, a field
--- in two panes, a bad width. Lists replace each other whole, never merged by index.
local function check_layout()
	local buffer = M.options.buffer
	if type(buffer.stack_below) ~= "number" or buffer.stack_below < 0 then
		notify("Config Error", '"buffer.stack_below" must be a number >= 0', vim.log.levels.ERROR)
		buffer.stack_below = defaults.buffer.stack_below
	end
	if type(buffer.wide_from) ~= "number" or buffer.wide_from < buffer.stack_below then
		notify("Config Error", '"buffer.wide_from" must be a number >= "buffer.stack_below"', vim.log.levels.ERROR)
		buffer.wide_from = math.max(defaults.buffer.wide_from, buffer.stack_below)
	end
	if buffer.layout == nil then
		return
	end
	if type(buffer.layout) ~= "table" then
		notify("Config Error", '"buffer.layout" must be a list of panes', vim.log.levels.ERROR)
		buffer.layout = nil
		return
	end
	local known, seen = {}, {}
	for _, entry in ipairs(buffer.fields or {}) do
		known[entry.field or ""] = true
	end
	for i, pane in ipairs(buffer.layout) do
		local where = string.format('"buffer.layout" pane %d', i)
		if pane.width ~= nil and pane.width ~= "full" and pane.width ~= "half" then
			notify("Config Warning", where .. ' has width "' .. tostring(pane.width) .. '": expected "full" or "half"', vim.log.levels.WARN)
		end
		if not pane.comments then
			for _, name in ipairs(type(pane.fields) == "table" and pane.fields or {}) do
				if not known[name] then
					notify("Config Warning", string.format('%s: field "%s" is not in "buffer.fields", skipped', where, name), vim.log.levels.WARN)
				elseif seen[name] then
					notify("Config Warning", string.format('%s: field "%s" is already in pane %d, skipped', where, name, seen[name]), vim.log.levels.WARN)
				else
					seen[name] = i
				end
			end
		end
	end
end

---`buffer.header`: `chip` is a field name, `cues` a list of field names. Anything else
---is dropped, so the header falls back to the fields found by their names.
local function check_header()
	local header = M.options.buffer.header
	if header == nil then
		return
	end
	local ok = type(header) == "table" and (header.chip == nil or type(header.chip) == "string")
	if ok and header.cues ~= nil then
		ok = type(header.cues) == "table"
		for _, name in ipairs(ok and header.cues or {}) do
			ok = ok and type(name) == "string"
		end
	end
	if not ok then
		notify("Config Error", '"buffer.header" must be { chip = "<field>", cues = { "<field>", ... } }', vim.log.levels.ERROR)
		M.options.buffer.header = nil
	end
end

function M.setup(opts)
	opts = opts or {}
	M.options = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)
	if opts.buffer and opts.buffer.layout then
		M.options.buffer.layout = vim.deepcopy(opts.buffer.layout)
	end
	if opts.buffer and opts.buffer.header and opts.buffer.header.cues then
		M.options.buffer.header.cues = vim.deepcopy(opts.buffer.header.cues)
	end

	if M.options.base_id == "" then
		notify("Config Error", '"base_id" is not set', vim.log.levels.ERROR)
	end
	if M.options.table_name == "" then
		notify("Config Error", '"table_name" is not set', vim.log.levels.ERROR)
	end
	if #M.options.pickers == 0 then
		notify("Config Warning", "no pickers configured", vim.log.levels.WARN)
	end
	for _, picker in ipairs(M.options.pickers) do
		if not picker.result_line or #picker.result_line == 0 then
			notify(
				"Config Warning",
				string.format('picker "%s" has no result_line configured', picker.name),
				vim.log.levels.WARN
			)
		end
		for _, condition in ipairs(picker.filters or {}) do
			if condition.by and condition.by ~= "email" then
				notify(
					"Config Error",
					string.format(
						'picker "%s" has a filter with invalid "by" value "%s" (expected "email")',
						picker.name,
						tostring(condition.by)
					),
					vim.log.levels.ERROR
				)
			end
		end
	end

	for _, buffer_field in ipairs(M.options.buffer.fields or {}) do
		if not buffer_field.key or buffer_field.key == "" then
			notify("Config Error", 'a "buffer.fields" entry is missing "key"', vim.log.levels.ERROR)
		end
		if not buffer_field.field or buffer_field.field == "" then
			notify(
				"Config Error",
				string.format('"buffer.fields" entry "%s" is missing "field"', tostring(buffer_field.key)),
				vim.log.levels.ERROR
			)
		end
		check_date_format(string.format('"buffer.fields" entry "%s"', tostring(buffer_field.key)), buffer_field.date_format)
	end
	for _, picker in ipairs(M.options.pickers) do
		for _, section in ipairs(picker.result_line or {}) do
			check_date_format(
				string.format('picker "%s" result_line "%s"', tostring(picker.name), tostring(section.field)),
				section.date_format
			)
		end
	end

	local style = M.options.buffer.style
	if style and style.section_border_character then
		if type(style.section_border_character) ~= "string" or style.section_border_character == "" then
			notify(
				"Config Error",
				'"buffer.style.section_border_character" must be a non-empty string',
				vim.log.levels.ERROR
			)
		end
	end
	if style and style.editable_section_border_color then
		if
			type(style.editable_section_border_color) ~= "string"
			or not style.editable_section_border_color:match("^#%x%x%x%x%x%x$")
		then
			notify(
				"Config Error",
				'"buffer.style.editable_section_border_color" must be a hex color like "#FFA500"',
				vim.log.levels.ERROR
			)
		end
	end

	if M.options.date_formats then
		for mode, template in pairs(M.options.date_formats) do
			if not vim.tbl_contains({ "datetime", "date", "time", "short_date", "short_date_with_year" }, mode) then
				notify(
					"Config Error",
					string.format(
						'"date_formats" has unknown key "%s" (expected "datetime", "date", "time", "short_date", or "short_date_with_year")',
						tostring(mode)
					),
					vim.log.levels.ERROR
				)
			elseif type(template) ~= "string" or template == "" then
				notify(
					"Config Error",
					string.format('"date_formats.%s" must be a non-empty string', mode),
					vim.log.levels.ERROR
				)
			end
		end
	end

	if not vim.tbl_contains(M.COPY_FORMATS, M.options.copy_format) then
		notify(
			"Config Error",
			string.format(
				'"copy_format" must be one of: %s (got "%s")',
				table.concat(M.COPY_FORMATS, ", "),
				tostring(M.options.copy_format)
			),
			vim.log.levels.ERROR
		)
		M.options.copy_format = defaults.copy_format
	end
	if type(M.options.keys) ~= "table" then
		notify("Config Error", '"keys" must be a table of action id -> key', vim.log.levels.ERROR)
		M.options.keys = {}
	end

	local autosave = M.options.buffer.autosave
	if type(autosave) ~= "table" then
		notify("Config Error", '"buffer.autosave" must be a table', vim.log.levels.ERROR)
		M.options.buffer.autosave = vim.deepcopy(defaults.buffer.autosave)
	else
		if type(autosave.enabled) ~= "boolean" then
			notify("Config Error", '"buffer.autosave.enabled" must be a boolean', vim.log.levels.ERROR)
			autosave.enabled = defaults.buffer.autosave.enabled
		end
		if type(autosave.debounce_ms) ~= "number" or autosave.debounce_ms < 0 then
			notify("Config Error", '"buffer.autosave.debounce_ms" must be a number >= 0', vim.log.levels.ERROR)
			autosave.debounce_ms = defaults.buffer.autosave.debounce_ms
		end
	end

	check_layout()
	check_header()

	for _, editable in ipairs(M.options.buffer.editable or {}) do
		if not editable.field or editable.field == "" then
			notify("Config Error", 'a "buffer.editable" entry is missing "field"', vim.log.levels.ERROR)
		end
		if editable.type ~= "select" and editable.type ~= "text" then
			notify(
				"Config Error",
				string.format(
					'"buffer.editable" entry for "%s" needs type "select" or "text", got "%s"',
					tostring(editable.field),
					tostring(editable.type)
				),
				vim.log.levels.ERROR
			)
		end
	end
end

---@param field string Airtable field name
---@return AirtableEditableField?
function M.editable_entry(field)
	for _, entry in ipairs(M.options.buffer.editable or {}) do
		if entry.field == field then
			return entry
		end
	end
	return nil
end

---@param field string
---@return boolean
function M.is_inline_editable(field)
	local entry = M.editable_entry(field)
	return entry ~= nil and entry.type == "text"
end

--- The H1 field. Case-insensitive, like section styling (`airtable.style.classify`),
--- so human-readable keys such as "Title" work.
---@param key any
---@return boolean
function M.is_title_key(key)
	return type(key) == "string" and key:lower() == "title"
end

---@param key string
---@return AirtableBufferField?
function M.buffer_field_by_key(key)
	for _, entry in ipairs(M.options.buffer.fields) do
		if entry.key == key then
			return entry
		end
	end
	return nil
end

---@param name string?
---@return (AirtablePicker & { formula: string? })?
function M.get_picker(name)
	local target = name or M.options.default_filter
	for _, picker in ipairs(M.options.pickers) do
		if picker.name == target then
			return vim.tbl_extend("force", picker, { formula = build_formula(picker) })
		end
	end
	notify("Unknown Picker", string.format('no picker named "%s"', target), vim.log.levels.ERROR)
	return nil
end

function M.picker_names()
	return vim.tbl_map(function(p)
		return p.name
	end, M.options.pickers)
end

function M.token()
	local value = os.getenv(M.options.token_env)
	if not value or value == "" then
		notify(
			"Missing Token",
			string.format('environment variable "%s" is not set', M.options.token_env),
			vim.log.levels.ERROR
		)
		return nil
	end
	return value
end

return M
