--- Which `buffer.fields` go in which pane of the record view: `buffer.layout` when set,
--- else groups built from facts only (editable or not, short or long), never from names.

local config = require("airtable.config")
local render = require("airtable.render")

local M = {}

--- Airtable field types shown as long text: their panes share the room left.
M.LONG_TYPES = { multilineText = true, richText = true }

M.OTHER = "Other"
M.COMMENTS = "Comments"

---@class AirtablePane
---@field id string
---@field kind 'header'|'fields'|'comments'
---@field title string
---@field keys string[] `buffer.fields` keys, in order
---@field half boolean
---@field long boolean

---@param schema table<string, AirtableFieldInfo>?
---@param entry AirtableBufferField
---@return boolean
local function is_long(schema, entry)
	local info = schema and schema[entry.field]
	return info ~= nil and M.LONG_TYPES[info.type] == true
end

---@param keys string[]
---@return string
local function title_of(keys, fallback)
	if #keys == 1 then
		return render.heading_for(keys[1])
	end
	return fallback
end

---@param id string
---@param keys string[]
---@param title string
---@param half boolean
---@param schema table<string, AirtableFieldInfo>?
---@return AirtablePane
local function fields_pane(id, keys, title, half, schema)
	local long = false
	for _, key in ipairs(keys) do
		local entry = config.buffer_field_by_key(key)
		long = long or (entry ~= nil and is_long(schema, entry))
	end
	return { id = id, kind = "fields", title = title, keys = keys, half = half, long = long }
end

---@param schema table<string, AirtableFieldInfo>?
---@return AirtablePane[] header first; the comments pane is in it, shown or not by the view
function M.resolve(schema)
	local fields = config.options.buffer.fields or {}
	local title_key = "title"
	local key_by_field, body = {}, {}
	for _, entry in ipairs(fields) do
		if config.is_title_key(entry.key) then
			title_key = entry.key
		else
			key_by_field[entry.field] = key_by_field[entry.field] or entry.key
			table.insert(body, entry)
		end
	end
	local panes = { { id = "header", kind = "header", title = "", keys = { title_key }, half = false, long = false } }

	local layout = config.options.buffer.layout
	if type(layout) == "table" then
		local used, has_comments = {}, false
		for i, spec in ipairs(layout) do
			if spec.comments then
				has_comments = true
				table.insert(panes, {
					id = "comments",
					kind = "comments",
					title = spec.title or M.COMMENTS,
					keys = {},
					half = spec.width == "half",
					long = false,
				})
			else
				local keys = {}
				for _, name in ipairs(spec.fields or {}) do
					local key = key_by_field[name]
					if key and not used[key] then
						used[key] = true
						table.insert(keys, key)
					end
				end
				if #keys > 0 then
					local title = spec.title or title_of(keys, "Pane " .. i)
					table.insert(panes, fields_pane("pane" .. i, keys, title, spec.width == "half", schema))
				end
			end
		end
		local rest = {}
		for _, entry in ipairs(body) do
			if not used[entry.key] then
				table.insert(rest, entry.key)
			end
		end
		if #rest > 0 then
			table.insert(panes, fields_pane("other", rest, M.OTHER, false, schema))
		end
		if not has_comments then
			table.insert(panes, { id = "comments", kind = "comments", title = M.COMMENTS, keys = {}, half = false, long = false })
		end
		return panes
	end

	local groups = {
		{ id = "editable", title = "Editable", editable = true, long = false },
		{ id = "editable_text", title = "Editable text", editable = true, long = true },
		{ id = "read_only", title = "Read-only", editable = false, long = false },
		{ id = "read_only_text", title = "Read-only text", editable = false, long = true },
	}
	for _, group in ipairs(groups) do
		local keys = {}
		for _, entry in ipairs(body) do
			local editable = config.editable_entry(entry.field) ~= nil
			if editable == group.editable and is_long(schema, entry) == group.long then
				table.insert(keys, entry.key)
			end
		end
		if #keys > 0 then
			table.insert(panes, fields_pane(group.id, keys, title_of(keys, group.title), false, schema))
		end
	end
	table.insert(panes, { id = "comments", kind = "comments", title = M.COMMENTS, keys = {}, half = false, long = false })
	return panes
end

return M
