--- Pure layout: record -> buffer lines + decoration extmarks + editable region specs.
--- Shared by the picker preview (read-only) and the record buffer (editable). Never
--- touches a buffer itself; see `apply_extmarks` and `airtable.regions` for that.

local config = require("airtable.config")
local format = require("airtable.format")
local style = require("airtable.style")
local ui = require("airtable.ui")

local M = {}

M.EMPTY = "_Empty._"
--- What an empty editable field shows in the record view's panes.
M.DASH = "—"
M.MAX_LABEL_WIDTH = 18
M.LABEL_GAP = 2
M.UNTITLED = "(untitled)"

local DEFAULT_LEFT_BORDER = "▌ "
local LEFT_BORDER_HL = "AirtableBar"
local DEFAULT_EDITABLE_BORDER_COLOR = "#FFA500"

--- Airtable field types whose value is a single line of text in the API.
M.SINGLE_LINE_TYPES = {
	singleLineText = true,
	url = true,
	email = true,
	phoneNumber = true,
	number = true,
	currency = true,
	percent = true,
}

--- Airtable field types that can be edited as plain text in the buffer.
M.INLINE_TYPES = vim.tbl_extend("force", M.SINGLE_LINE_TYPES, {
	multilineText = true,
	richText = true,
})

M.NUMERIC_TYPES = { number = true, currency = true, percent = true }

---@class AirtableRegionSpec
---@field key string buffer.fields key
---@field field string Airtable field name
---@field kind 'inline'|'block' inline: starts mid-line after a prefix (title, "Key: ").
---  block: whole lines (plain sections), always starts at col 0 and ends at eol.
---@field start_row integer 0-based
---@field start_col integer 0-based byte col
---@field end_row integer
---@field end_col integer exclusive
---@field baseline string Value as last known on Airtable, in buffer-text form
---@field field_type string? Airtable field type, if the schema was available
---@field single_line boolean
---@field placeholder string Shown when the region is empty
---@field hl string? Highlight applied over the region's text
---@field border { [1]: string, [2]: string }? Left border drawn on each row (block only)

---@class AirtableLayout
---@field lines string[]
---@field extmarks { line: integer, col: integer, opts: table }[]
---@field regions AirtableRegionSpec[]
---@field sections { key: string, row: integer }[] First row of each section, in order

function M.left_border()
	local s = config.options.buffer.style
	return (s and s.section_border_character) or DEFAULT_LEFT_BORDER
end

--- Sections listed in buffer.editable (any type) get a distinct border color.
---@param field string
---@return string highlight_group
function M.border_hl(field)
	if not config.editable_entry(field) then
		return LEFT_BORDER_HL
	end
	local s = config.options.buffer.style
	return ui.fg((s and s.editable_section_border_color) or DEFAULT_EDITABLE_BORDER_COLOR)
end

local function heading_for(key)
	return key:sub(1, 1):upper() .. key:sub(2)
end

---@param info AirtableFieldInfo?
---@return table<string, string> choice name -> Airtable color name
local function choice_colors(info)
	local colors = {}
	for _, choice in ipairs(info and info.choices or {}) do
		colors[choice.name] = choice.color
	end
	return colors
end

---One pill per value, colored like the choice in Airtable.
---@param heading string
---@param values string[]
---@param info AirtableFieldInfo?
---@param border string
---@param border_hl string
---@return { [1]: string, [2]: string }[]
local function pill_line_chunks(heading, values, info, border, border_hl)
	if #values == 0 then
		return { { border, border_hl }, { heading .. ": ", "AirtableSection" }, { M.EMPTY, "AirtableEmpty" } }
	end
	local colors = choice_colors(info)
	local chunks = { { border, border_hl }, { heading .. " ", "AirtableSection" } }
	for i, value in ipairs(values) do
		if i > 1 then
			table.insert(chunks, { " " })
		end
		vim.list_extend(chunks, ui.pill(value, style.value_color(colors[value], value)))
	end
	return chunks
end

local function border_mark(row, border, border_hl)
	return {
		line = row,
		col = 0,
		opts = { virt_text = { { border, border_hl } }, virt_text_pos = "inline", right_gravity = false },
	}
end

---@param row integer
---@param width integer
local function section_mark(row, width)
	return { line = row, col = 0, opts = { hl_group = "AirtableSection", end_col = width } }
end

--- Wider than any window: a rule reaches the edge whatever the width (prs does the same).
M.RULE_WIDTH = 500

---A faint line below the last text row of each section but the last.
---@param lines string[]
---@param sections { key: string, row: integer }[]
---@param virtual_rows table<integer, boolean> rows drawn by overlay text on an empty line
---@return { line: integer, col: integer, opts: table }[]
local function rule_marks(lines, sections, virtual_rows)
	local marks = {}
	for i = 2, #sections do
		local row = sections[i].row - 1
		--- Never walk past the previous section's start, so two boundaries can't share a row.
		while row > sections[i - 1].row and lines[row + 1] == "" and not virtual_rows[row] do
			row = row - 1
		end
		table.insert(marks, {
			line = row,
			col = 0,
			opts = { virt_lines = { { { ("─"):rep(M.RULE_WIDTH), "AirtableRule" } } } },
		})
	end
	return marks
end

---The value of the table's first `lastModifiedTime` field, when the schema has one.
---@param record AirtableRecord
---@param schema table<string, AirtableFieldInfo>
---@return string?
local function updated_text(record, schema)
	local names = vim.tbl_keys(schema)
	table.sort(names)
	for _, name in ipairs(names) do
		local value = record.fields[name]
		if schema[name].type == "lastModifiedTime" and type(value) == "string" and format.looks_like_date(value) then
			return "updated " .. format.date(value, "relative")
		end
	end
end

---@param record AirtableRecord
---@param opts { exclude: table<string, boolean>?, skip_missing: boolean?, editable: boolean?, schema: table<string, AirtableFieldInfo>?, values: table<string, string>? }?
---  editable: produce editable regions for `type = "text"` buffer.editable fields.
---  schema: the table's fields (api.get_fields), to reject non-text fields, detect
---    single-line ones and color select values. Unknown fields are treated as
---    multi-line text.
---  values: field name -> buffer text overriding the record's value (unsaved edits).
---@return AirtableLayout
function M.layout(record, opts)
	opts = opts or {}
	--- Row mode, for the panes of the record view: labelled rows, no `##` headings, empty
	--- read-only fields left out.
	local rows = opts.rows == true
	local exclude = opts.exclude or {}
	local values = opts.values or {}
	local schema = opts.schema or {}
	local field_types = {}
	for name, info in pairs(schema) do
		field_types[name] = info.type
	end
	local fields = config.options.buffer.fields

	local lines, extmarks, regions, sections = {}, {}, {}, {}
	local virtual_rows = {}

	local function is_inline(field)
		if not opts.editable or not config.is_inline_editable(field) then
			return false
		end
		local field_type = field_types[field]
		return field_type == nil or M.INLINE_TYPES[field_type] == true
	end

	local function add_region(entry, spec)
		spec.key = entry.key
		spec.field = entry.field
		spec.field_type = field_types[entry.field]
		table.insert(regions, spec)
	end

	local title_entry
	for _, entry in ipairs(fields) do
		if config.is_title_key(entry.key) then
			title_entry = entry
			break
		end
	end

	local people, label_width, pending_blank = {}, 0, false
	if rows then
		for _, entry in ipairs(fields) do
			if not config.is_title_key(entry.key) and not exclude[entry.key] and (not opts.keys or opts.keys[entry.key]) then
				label_width = math.max(label_width, vim.fn.strdisplaywidth(heading_for(entry.key)))
			end
		end
		label_width = math.min(label_width, M.MAX_LABEL_WIDTH) + M.LABEL_GAP
	end

	---@return boolean shown false when the field is hidden: empty and read-only
	local function add_row(entry, raw)
		local field, key = entry.field, entry.key
		local editable = config.editable_entry(field) ~= nil
		local inline = is_inline(field)
		local field_type = field_types[field]
		local border, border_hl = M.left_border(), M.border_hl(field)
		local label = heading_for(key)
		local text = format.display(raw, entry.date_format, "datetime")
		local empty = not inline and text == ""
		if empty and not editable then
			return false
		end

		local short
		if inline then
			short = M.SINGLE_LINE_TYPES[field_type or ""] == true
		else
			short = field_type ~= "multilineText" and field_type ~= "richText" and not text:find("\n", 1, true)
		end
		--- A pane of one plain field is named by its border: only the body.
		if not opts.labelled and style.classify(key) == "plain" then
			short = false
		end

		if pending_blank then
			table.insert(lines, "")
			pending_blank = false
		end
		table.insert(sections, { key = key, row = #lines })

		local function label_mark(row)
			table.insert(extmarks, { line = row, col = 0, opts = { hl_group = "AirtableLabel", end_col = #label } })
		end
		local function bar(row)
			if editable then
				table.insert(extmarks, border_mark(row, border, border_hl))
			else
				table.insert(extmarks, border_mark(row, (" "):rep(vim.fn.strdisplaywidth(border)), "Normal"))
			end
		end
		local prefix = label .. (" "):rep(math.max(M.LABEL_GAP, label_width - vim.fn.strdisplaywidth(label)))

		if short and inline then
			local baseline = format.field(raw)
			local value = (values[field] or baseline):gsub("\n", " ")
			table.insert(lines, prefix .. value)
			label_mark(#lines - 1)
			add_region(entry, {
				kind = "inline",
				start_row = #lines - 1,
				start_col = #prefix,
				end_row = #lines - 1,
				end_col = #prefix + #value,
				baseline = baseline,
				single_line = true,
				placeholder = M.DASH,
				border = { border, border_hl },
			})
			return true
		end

		if short then
			local line, marks = prefix, {}
			if empty then
				table.insert(marks, { #line, #line + #M.DASH, "AirtableEmpty" })
				line = line .. M.DASH
			elseif format.is_person(raw) then
				--- Coloured by the view (`AirtablePerson`, `AirtableMe` for the viewer), which
				--- knows who that is.
				for i, person in ipairs(format.people(raw)) do
					local name = "@" .. tostring(person.name or person.email or person.id)
					line = line .. (i > 1 and " " or "")
					table.insert(people, { line = #lines, col = #line, end_col = #line + #name, id = person.id, email = person.email })
					line = line .. name
				end
			elseif field_type == "singleSelect" or field_type == "multipleSelects" or style.classify(key) == "pill" then
				local colors = choice_colors(schema[field])
				local is_status = style.key_has(key, { "status" })
				for i, value in ipairs(format.values(raw)) do
					local look = is_status and style.status(field, value, schema[field])
					local shown = " " .. ((look and look.icon) and (look.icon .. " ") or "") .. value .. " "
					line = line .. (i > 1 and " " or "")
					local color = look and look.color or style.value_color(colors[value], value)
					local chunks = ui.pill("x", color)
					table.insert(marks, { #line, #line + #shown, #chunks == 3 and chunks[2][2] or "Normal" })
					line = line .. shown
				end
			else
				line = line .. text
			end
			table.insert(lines, line)
			label_mark(#lines - 1)
			bar(#lines - 1)
			for _, mark in ipairs(marks) do
				table.insert(extmarks, { line = #lines - 1, col = mark[1], opts = { hl_group = mark[3], end_col = mark[2] } })
			end
			return true
		end

		if opts.labelled then
			table.insert(lines, label)
			label_mark(#lines - 1)
			table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
		end
		if inline then
			local baseline = format.field(raw)
			local single_line = M.SINGLE_LINE_TYPES[field_type or ""] == true
			local value = values[field] or baseline
			local body = vim.split(single_line and value:gsub("\n", " ") or value, "\n", { plain = true })
			local start_row = #lines
			vim.list_extend(lines, body)
			add_region(entry, {
				kind = "block",
				start_row = start_row,
				start_col = 0,
				end_row = #lines - 1,
				end_col = #lines[#lines],
				baseline = baseline,
				single_line = single_line,
				placeholder = M.DASH,
				border = { border, border_hl },
			})
		else
			for _, body_line in ipairs(vim.split(empty and M.DASH or text, "\n", { plain = true })) do
				table.insert(lines, body_line)
				table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
				if empty then
					table.insert(extmarks, { line = #lines - 1, col = 0, opts = { hl_group = "AirtableEmpty", end_col = #M.DASH } })
				end
			end
		end
		pending_blank = true
		return true
	end
	if opts.title ~= false then
		table.insert(sections, { key = title_entry and title_entry.key or "title", row = 0 })
	end

	if opts.title == false then
		lines = {}
	elseif title_entry and is_inline(title_entry.field) then
		local baseline = (format.field(record.fields[title_entry.field]):gsub("\n", " "))
		local text = ((values[title_entry.field] or baseline):gsub("\n", " "))
		lines = { "# " .. text, "" }
		add_region(title_entry, {
			kind = "inline",
			start_row = 0,
			start_col = 2,
			end_row = 0,
			end_col = 2 + #text,
			baseline = baseline,
			single_line = true,
			placeholder = M.UNTITLED,
		})
	else
		local title = title_entry and format.display(record.fields[title_entry.field], title_entry.date_format, nil) or ""
		if title == "" then
			title = M.UNTITLED
		end
		lines = { "# " .. title, "" }
	end

	if opts.title ~= false and title_entry and config.editable_entry(title_entry.field) then
		table.insert(extmarks, {
			line = 0,
			col = 0,
			opts = { virt_text = { { M.left_border(), M.border_hl(title_entry.field) } }, virt_text_pos = "inline" },
		})
	end
	if opts.header then
		return { lines = { lines[1] }, extmarks = extmarks, regions = regions, sections = sections, virtual_rows = {} }
	end
	local headings = opts.headings ~= false

	for _, entry in ipairs(fields) do
		local key = entry.key
		local field = entry.field
		if config.is_title_key(key) or exclude[key] or (opts.keys and not opts.keys[key]) then
			goto continue
		end

		local raw_value = record.fields[field]
		if raw_value == nil and opts.skip_missing then
			goto continue
		end
		if rows then
			add_row(entry, raw_value)
			goto continue
		end

		local heading = heading_for(key)
		local section_style = style.classify(key)
		local border = M.left_border()
		local border_hl = M.border_hl(field)
		table.insert(sections, { key = key, row = #lines })

		if is_inline(field) then
			local baseline = format.field(raw_value)
			local single_line = M.SINGLE_LINE_TYPES[field_types[field] or ""] == true
			local text = values[field] or baseline
			if single_line then
				text = text:gsub("\n", " ")
			end
			local body = vim.split(text, "\n", { plain = true })

			if section_style == "heading" then
				local prefix = heading .. ": "
				table.insert(lines, "")
				local start_row = #lines
				table.insert(lines, prefix .. body[1])
				for i = 2, #body do
					table.insert(lines, body[i])
				end
				local end_row = #lines - 1
				table.insert(extmarks, { line = start_row, col = 0, opts = { hl_group = "AirtableSection", end_col = #prefix } })
				add_region(entry, {
					kind = "inline",
					start_row = start_row,
					start_col = #prefix,
					end_row = end_row,
					end_col = #lines[end_row + 1],
					baseline = baseline,
					single_line = single_line,
					placeholder = M.EMPTY,
					hl = "Title",
					--- Drawn per row by regions.decorate, since the value can gain lines.
					border = { border, border_hl },
				})
				table.insert(lines, "")
			else
				--- Pill-classified keys render as plain sections when inline-editable:
				--- a pill is virtual text, which can't be typed into.
				if headings then
					table.insert(lines, "## " .. heading)
					table.insert(extmarks, section_mark(#lines - 1, #lines[#lines]))
					table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
					table.insert(lines, "")
					table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
				end
				local start_row = #lines
				vim.list_extend(lines, body)
				local end_row = #lines - 1
				add_region(entry, {
					kind = "block",
					start_row = start_row,
					start_col = 0,
					end_row = end_row,
					end_col = #lines[end_row + 1],
					baseline = baseline,
					single_line = single_line,
					placeholder = M.EMPTY,
					border = { border, border_hl },
				})
				table.insert(lines, "")
			end
			goto continue
		end

		local text = format.display(raw_value, entry.date_format, "datetime")
		if text == "" then
			text = M.EMPTY
		end

		if section_style == "pill" then
			table.insert(lines, "")
			table.insert(lines, "")
			virtual_rows[#lines - 1] = true
			table.insert(extmarks, {
				line = #lines - 1,
				col = 0,
				opts = {
					virt_text = pill_line_chunks(
						heading,
						vim.tbl_map(function(value)
							return format.display(value, entry.date_format, "datetime")
						end, format.values(raw_value)),
						schema[field],
						border,
						border_hl
					),
					virt_text_pos = "overlay",
				},
			})
			table.insert(lines, "")
		elseif section_style == "heading" then
			local line = heading .. ": " .. text
			table.insert(lines, "")
			table.insert(lines, line)
			table.insert(extmarks, { line = #lines - 1, col = 0, opts = { hl_group = "AirtableSection", end_col = #line } })
			--- Read-only heading lines have no bar; editable ones (select fields) do, like
			--- every other editable section.
			if config.editable_entry(field) then
				table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
			end
			table.insert(lines, "")
		else
			if headings then
				table.insert(lines, "## " .. heading)
				table.insert(extmarks, section_mark(#lines - 1, #lines[#lines]))
				table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
				table.insert(lines, "")
				table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
			end
			for _, body_line in ipairs(vim.split(text, "\n", { plain = true })) do
				table.insert(lines, body_line)
				table.insert(extmarks, border_mark(#lines - 1, border, border_hl))
				if body_line == M.EMPTY then
					table.insert(extmarks, {
						line = #lines - 1,
						col = 0,
						opts = { hl_group = "AirtableEmpty", end_col = #M.EMPTY },
					})
				end
			end
			table.insert(lines, "")
		end

		::continue::
	end

	if not rows then
		vim.list_extend(extmarks, rule_marks(lines, sections, virtual_rows))
	end
	local updated = opts.title ~= false and updated_text(record, schema)
	if updated and lines[2] == "" then
		table.insert(extmarks, {
			line = 1,
			col = 0,
			opts = { virt_text = { { updated, "Comment" } }, virt_text_pos = "overlay" },
		})
	end

	return { lines = lines, extmarks = extmarks, regions = regions, sections = sections, people = people }
end

M.updated_text = updated_text
M.heading_for = heading_for

---Drops the blank rows at both ends of a layout (a pane's border frames it already).
---Rows holding a region or a mark (a pill is drawn on an empty row) are kept.
---@param layout AirtableLayout
---@return AirtableLayout
function M.trim(layout)
	local kept = {}
	for _, mark in ipairs(layout.extmarks) do
		if not mark.opts.virt_lines then
			kept[mark.line] = true
		end
	end
	for _, region in ipairs(layout.regions) do
		for row = region.start_row, region.end_row do
			kept[row] = true
		end
	end
	local function blank(row)
		return layout.lines[row + 1] == "" and not kept[row]
	end
	local first, last = 0, #layout.lines - 1
	while first <= last and blank(first) do
		first = first + 1
	end
	while last >= first and blank(last) do
		last = last - 1
	end
	if first > last then
		return { lines = { "" }, extmarks = {}, regions = {}, sections = {} }
	end
	local function shift(row)
		return math.max(0, math.min(row, last) - first)
	end
	local lines = vim.list_slice(layout.lines, first + 1, last + 1)
	local extmarks = {}
	for _, mark in ipairs(layout.extmarks) do
		if mark.line >= first and mark.line <= last then
			table.insert(extmarks, { line = mark.line - first, col = mark.col, opts = mark.opts })
		end
	end
	local regions = vim.tbl_map(function(region)
		return vim.tbl_extend("force", region, {
			start_row = region.start_row - first,
			end_row = region.end_row - first,
		})
	end, layout.regions)
	local sections = vim.tbl_map(function(section)
		return { key = section.key, row = shift(section.row) }
	end, layout.sections)
	local people = {}
	for _, person in ipairs(layout.people or {}) do
		if person.line >= first and person.line <= last then
			table.insert(people, vim.tbl_extend("force", person, { line = person.line - first }))
		end
	end
	return { lines = lines, extmarks = extmarks, regions = regions, sections = sections, people = people }
end

---@param buf integer
---@param ns integer
---@param extmarks { line: integer, col: integer, opts: table }[]
function M.apply_extmarks(buf, ns, extmarks)
	for _, mark in ipairs(extmarks) do
		pcall(vim.api.nvim_buf_set_extmark, buf, ns, mark.line, mark.col, mark.opts)
	end
end

return M
