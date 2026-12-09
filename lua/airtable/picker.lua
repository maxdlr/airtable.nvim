local actions = require("airtable.actions")
local api = require("airtable.api")
local config = require("airtable.config")
local edit = require("airtable.edit")
local format = require("airtable.format")
local honcho = require("honcho")
local notify = require("airtable.notify")
local render = require("airtable.render")
local style = require("airtable.style")
local ui = require("airtable.ui")
local view = require("airtable.view")

local M = {}

local DEFAULT_HL_BY_POSITION = {
	"SnacksPickerIdentifier",
	"SnacksPickerSpecial",
}
local DEFAULT_HL_FALLBACK = "SnacksPickerComment"

---@param hl string|{value: string, color: string}[]|nil
---@param position integer
---@param text string?
---@return string
local function resolve_hl(hl, position, text)
	if hl == nil then
		return DEFAULT_HL_BY_POSITION[position] or DEFAULT_HL_FALLBACK
	end

	if type(hl) == "table" then
		for _, rule in ipairs(hl) do
			if rule.value == text then
				return resolve_hl(rule.color, position, text)
			end
		end
		return DEFAULT_HL_BY_POSITION[position] or DEFAULT_HL_FALLBACK
	end

	return ui.fg(hl)
end

local function ordinal_text(record, result_line)
	local parts = {}
	for _, section in ipairs(result_line) do
		local text = format.field(record.fields[section.field])
		if text ~= "" then
			table.insert(parts, text)
		end
	end
	return table.concat(parts, " ")
end

local DEEP_SEARCH_PREFIX = "--"

local function deep_search_text(record)
	local parts = {}
	for _, entry in ipairs(config.options.buffer.fields) do
		local text = format.field(record.fields[entry.field])
		if text ~= "" then
			table.insert(parts, text)
		end
	end
	return table.concat(parts, " "):lower()
end

-- Patches the matcher instance's match method in place instead of wrapping it, since
-- Snacks drives matching through this exact object per picker.
---@param picker snacks.Picker
local function patch_matcher_for_deep_search(picker)
	local matcher = picker.matcher
	local original_match = matcher.match
	local DEFAULT_SCORE = require("snacks.picker.core.matcher").DEFAULT_SCORE

	matcher.match = function(self, item)
		local pattern = self.pattern or ""
		if pattern:sub(1, #DEEP_SEARCH_PREFIX) == DEEP_SEARCH_PREFIX then
			local query = vim.trim(pattern:sub(#DEEP_SEARCH_PREFIX + 1))
			if query == "" then
				return DEFAULT_SCORE
			end

			item._deep_search_text = item._deep_search_text or deep_search_text(item.record)
			if item._deep_search_text:find(query:lower(), 1, true) then
				return DEFAULT_SCORE
			end
			return 0
		end

		return original_match(self, item)
	end
end

---@param record AirtableRecord
---@param picker AirtablePicker
---@return snacks.picker.Highlight[]
local function make_display(record, picker)
	local sections = {}

	local icon_spec = config.resolve_prefix_icon(record, picker)
	if icon_spec ~= "" then
		if type(icon_spec) == "table" then
			table.insert(sections, { icon_spec.icon, resolve_hl(icon_spec.color or "Normal", 0) })
		else
			table.insert(sections, { icon_spec, "Normal" })
		end
	end

	for i, section in ipairs(picker.result_line) do
		local text = format.display(record.fields[section.field], section.date_format, "date")
		if text == "" then
			text = "—"
		end
		table.insert(sections, { text, resolve_hl(section.hl, i, text) })
	end

	local chunks = {}
	for i, section in ipairs(sections) do
		if i > 1 then
			table.insert(chunks, { " • ", "Comment" })
		end
		table.insert(chunks, { section[1], section[2] })
	end
	return chunks
end

local function buffer_keys_shown_in_result_line(result_line)
	local shown_field_names = {}
	for _, section in ipairs(result_line) do
		shown_field_names[section.field] = true
	end

	local exclude = {}
	for _, entry in ipairs(config.options.buffer.fields) do
		if shown_field_names[entry.field] then
			exclude[entry.key] = true
		end
	end
	return exclude
end

local PREVIEW_NS = vim.api.nvim_create_namespace("airtable_preview")

---@param result_line AirtableResultSection[]
---@param schema fun(): table<string, AirtableFieldInfo>? once loaded, to color select values
---@return fun(ctx: snacks.picker.preview.ctx)
local function make_previewer(result_line, schema)
	local exclude = buffer_keys_shown_in_result_line(result_line)

	return function(ctx)
		ctx.preview:reset()
		local layout = render.layout(ctx.item.record, { exclude = exclude, skip_missing = true, schema = schema() })
		ctx.preview:set_lines(layout.lines)
		ctx.preview:set_title("Preview")
		vim.bo[ctx.buf].filetype = "markdown"
		vim.api.nvim_buf_clear_namespace(ctx.buf, PREVIEW_NS, 0, -1)
		render.apply_extmarks(ctx.buf, PREVIEW_NS, layout.extmarks)
	end
end

---@param record AirtableRecord
---@param picker AirtablePicker
---@return snacks.picker.Item
local function make_item(record, picker)
	return {
		text = ordinal_text(record, picker.result_line),
		record = record,
	}
end

---@param snacks_picker snacks.Picker
---@param item snacks.picker.Item
local function apply_updated_record(snacks_picker, item, updated_record)
	item.record = updated_record
	snacks_picker.list:update({ force = true })
end

---@param field string
---@return boolean
local function shown_in_buffer(field)
	for _, entry in ipairs(config.options.buffer.fields) do
		if entry.field == field then
			return true
		end
	end
	return false
end

-- All actions but opening the record buffer keep the list open and refocus it after.
---@param snacks_picker snacks.Picker
---@param item snacks.picker.Item
local function open_record_action_menu(snacks_picker, item)
	local record = item.record

	local function refocus()
		if snacks_picker and not snacks_picker.closed then
			snacks_picker:focus()
		end
	end
	local function updated(updated_record)
		apply_updated_record(snacks_picker, item, updated_record)
		refocus()
	end

	local record_actions = actions.record_actions(record.id, refocus)
	local items = {
		{
			icon = style.ICONS.record,
			label = "Open record",
			color = style.MENU.navigate,
			desc = "in a buffer",
			action = function()
				snacks_picker:close()
				view.open(record.id)
			end,
		},
		record_actions.browser,
		record_actions.copy_url,
		record_actions.comments,
	}

	local editable = config.options.buffer.editable or {}
	if #editable > 0 then
		table.insert(items, honcho.separator("edit"))
	end
	for _, entry in ipairs(editable) do
		table.insert(items, edit.item(entry, function()
			if entry.type == "select" then
				edit.select(record, entry.field, updated, refocus)
			elseif shown_in_buffer(entry.field) then
				snacks_picker:close()
				view.open(record.id, { focus_field = entry.field })
			else
				edit.text(record, entry.field, updated)
			end
		end))
	end

	honcho.menu(actions.menu_title(record), items, { border_color = config.options.menu.border_color, on_cancel = refocus })
end

---@return { close: fun() }
local function show_loading_modal()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"

	local width, height = 12, 3
	local win = vim.api.nvim_open_win(buf, false, {
		relative = "editor",
		width = width,
		height = height,
		row = math.floor((vim.o.lines - height) / 2),
		col = math.floor((vim.o.columns - width) / 2),
		border = "rounded",
		style = "minimal",
		focusable = false,
		zindex = 250,
	})
	vim.wo[win].winhighlight = "NormalFloat:NormalFloat"

	local timer = assert(vim.uv.new_timer())
	timer:start(0, 80, function()
		vim.schedule(function()
			if not vim.api.nvim_win_is_valid(win) then
				timer:stop()
				timer:close()
				return
			end
			local spinner = Snacks.util.spinner()
			local line = string.rep(" ", math.max(0, math.floor((width - 1 - vim.fn.strdisplaywidth(spinner)) / 2)))
				.. spinner
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", line, "" })
		end)
	end)

	local closed = false
	return {
		close = function()
			if closed then
				return
			end
			closed = true
			timer:stop()
			timer:close()
			-- close() may run from fetch_records's callback in a fast-event context.
			vim.schedule(function()
				if vim.api.nvim_win_is_valid(win) then
					vim.api.nvim_win_close(win, true)
				end
			end)
		end,
	}
end

---@param picker AirtablePicker
---@param fetch_records fun(callback: fun(records: AirtableRecord[]?, err: AirtableError?))
function M.pick(picker, fetch_records)
	local snacks_picker ---@type snacks.Picker?
	local loading_modal = show_loading_modal()
	local schema
	api.get_fields(function(fields)
		schema = fields
	end)

	snacks_picker = Snacks.picker.pick({
		title = picker.name,
		show_empty = false,
		-- otherwise closes on focus change when a sub-picker/edit window opens on top
		auto_close = false,
		format = function(item)
			return make_display(item.record, picker)
		end,
		preview = make_previewer(picker.result_line, function()
			return schema
		end),
		finder = function(_, _)
			return function(cb)
				-- Bridges fetch_records's async callback into Snacks' coroutine-based
				-- finder via suspend/resume, same pattern as Snacks' own proc.lua source.
				-- Guarded with `done` since the callback could fire before suspend() runs.
				local async = require("snacks.picker.util.async").running()
				local done = false

				fetch_records(function(records, err)
					loading_modal.close()
					if err then
						notify.error(err)
					elseif #records == 0 then
						notify.notify(
							"No Records",
							string.format('no records for picker "%s"', picker.name),
							vim.log.levels.INFO
						)
					else
						for _, record in ipairs(records) do
							cb(make_item(record, picker))
						end
					end
					done = true
					if async then
						async:resume()
					end
				end)

				if async and not done then
					async:suspend()
				end
			end
		end,
		confirm = function(p, item)
			if item then
				open_record_action_menu(p, item)
			end
		end,
	})

	patch_matcher_for_deep_search(snacks_picker)
end

return M
