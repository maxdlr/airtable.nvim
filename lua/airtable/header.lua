--- The record view's header: the title, a row of cues (the status chip first, then
--- priority, who, flag…), and a rule. Pure: record in, lines and decorations out.
--- A cue with no value is not drawn; what does not fit the width is dropped.

local config = require("airtable.config")
local format = require("airtable.format")
local render = require("airtable.render")
local style = require("airtable.style")
local ui = require("airtable.ui")

local M = {}

M.CHIP_WORDS = { "status" }
--- Words of a `buffer.fields` key that make its field a cue, in the order shown.
M.CUE_WORDS = { "priority", "assignee", "flag", "loe", "raf" }
M.MAX_CUE_ROWS = 2
M.INDENT = 2
M.SEPARATOR = "  "

---Cue rows needed before the rule: the title row, the cues, the rule.
---@param cue_rows integer
---@return integer
function M.height(cue_rows)
	return 2 + cue_rows
end

---@return string? Airtable field name of the status chip
local function chip_field()
	local header = config.options.buffer.header
	if header and header.chip then
		return header.chip
	end
	for _, entry in ipairs(config.options.buffer.fields or {}) do
		if not config.is_title_key(entry.key) and style.key_has(entry.key, M.CHIP_WORDS) then
			return entry.field
		end
	end
end

---@param chip string?
---@return string[] Airtable field names
function M.cue_fields(chip)
	local header = config.options.buffer.header
	if header and header.cues then
		return header.cues
	end
	local found = {}
	for _, word in ipairs(M.CUE_WORDS) do
		for _, entry in ipairs(config.options.buffer.fields or {}) do
			if
				entry.field ~= chip
				and not config.is_title_key(entry.key)
				and style.key_has(entry.key, { word })
				and not vim.tbl_contains(found, entry.field)
			then
				table.insert(found, entry.field)
			end
		end
	end
	return found
end

---@param person table
---@param viewer { id: string, email: string? }?
---@return boolean
function M.is_viewer(person, viewer)
	return viewer ~= nil and ((person.id ~= nil and person.id == viewer.id) or (viewer.email ~= nil and person.email == viewer.email))
end

---`@name` for each person, the viewer in bold.
---@param raw any
---@param viewer { id: string, email: string? }?
---@return { [1]: string, [2]: string }[]
function M.person_chunks(raw, viewer)
	local chunks = {}
	for _, person in ipairs(format.people(raw)) do
		if #chunks > 0 then
			table.insert(chunks, { " " })
		end
		table.insert(chunks, {
			"@" .. tostring(person.name or person.email or person.id),
			M.is_viewer(person, viewer) and "AirtableMe" or "AirtablePerson",
		})
	end
	return chunks
end

---@param name string "LOE (Jours)" -> "LOE"
---@return string
local function short_label(name)
	return (vim.trim((name:gsub("%s*%b()", ""))))
end

---@param chunks { [1]: string, [2]: string? }[]
---@return integer cells
local function width_of(chunks)
	local cells = 0
	for _, chunk in ipairs(chunks) do
		cells = cells + vim.fn.strdisplaywidth(chunk[1])
	end
	return cells
end

---The chunks of the status chip: its icon and value, in the colour of the status.
---@param field string
---@param raw any
---@param info AirtableFieldInfo?
---@return { [1]: string, [2]: string? }[]?
local function chip_chunks(field, raw, info)
	local value = format.values(raw)[1]
	if not value then
		return nil
	end
	local look = style.status(field, value, info)
	return ui.pill((look.icon and (look.icon .. " ") or "") .. value, look.color)
end

---@param field string
---@param raw any
---@param info AirtableFieldInfo?
---@param viewer { id: string, email: string? }?
---@return { [1]: string, [2]: string? }[]?
local function cue_chunks(field, raw, info, viewer)
	local values = format.values(raw)
	if #values == 0 then
		return nil
	end
	if format.is_person(raw) then
		return M.person_chunks(raw, viewer)
	end
	local kind = info and info.type
	if kind == "singleSelect" or kind == "multipleSelects" then
		local colors = {}
		for _, choice in ipairs(info.choices or {}) do
			colors[choice.name] = choice.color
		end
		local chunks = {}
		for i, value in ipairs(values) do
			if i > 1 then
				table.insert(chunks, { " " })
			end
			vim.list_extend(chunks, ui.pill(value, style.value_color(colors[value], value)))
		end
		return chunks
	end
	local text = table.concat(values, ", ")
	if format.looks_like_date(text) then
		text = format.date(text, "relative")
	end
	return { { short_label(field) .. " ", "AirtableCue" }, { text } }
end

---Packs cues into at most `MAX_CUE_ROWS` rows of `width` cells; the ones left over are dropped.
---@param cues { [1]: string, [2]: string? }[][]
---@param width integer
---@return { [1]: string, [2]: string? }[][] rows
function M.pack(cues, width)
	local rows, row, used = {}, nil, 0
	local room = math.max(1, width - M.INDENT)
	for _, cue in ipairs(cues) do
		local cells = width_of(cue)
		local gap = row and #M.SEPARATOR or 0
		if row and used + gap + cells > room then
			if #rows >= M.MAX_CUE_ROWS then
				break
			end
			row, used, gap = nil, 0, 0
		end
		if not row then
			row = { { string.rep(" ", M.INDENT) } }
			table.insert(rows, row)
		else
			table.insert(row, { M.SEPARATOR })
		end
		vim.list_extend(row, cue)
		used = used + gap + cells
	end
	return rows
end

---@class AirtableHeaderOptions
---@field schema table<string, AirtableFieldInfo>?
---@field values table<string, string>? unsaved text edits
---@field editable boolean?
---@field width integer cells of the window
---@field viewer { id: string, email: string? }?

---@param record AirtableRecord
---@param opts AirtableHeaderOptions
---@return AirtableLayout layout
---@return integer cue_rows
function M.layout(record, opts)
	local schema = opts.schema or {}
	local layout = render.layout(record, {
		header = true,
		editable = opts.editable,
		schema = schema,
		values = opts.values,
	})
	local chip = chip_field()
	local cues, has_people = {}, false
	local chip_cue = chip and chip_chunks(chip, record.fields[chip], schema[chip])
	if chip_cue then
		table.insert(cues, chip_cue)
	end
	for _, field in ipairs(M.cue_fields(chip)) do
		local cue = cue_chunks(field, record.fields[field], schema[field], opts.viewer)
		has_people = has_people or format.is_person(record.fields[field])
		if cue and #cue > 0 then
			table.insert(cues, cue)
		end
	end
	local rows = M.pack(cues, opts.width)
	layout.has_people = has_people
	for _, row in ipairs(rows) do
		table.insert(layout.lines, "")
		table.insert(layout.extmarks, {
			line = #layout.lines - 1,
			col = 0,
			opts = { virt_text = row, virt_text_pos = "overlay" },
		})
	end
	table.insert(layout.lines, "")
	table.insert(layout.extmarks, {
		line = #layout.lines - 1,
		col = 0,
		opts = { virt_text = { { ("─"):rep(render.RULE_WIDTH), "AirtableRule" } }, virt_text_pos = "overlay" },
	})
	return layout, #rows
end

return M
