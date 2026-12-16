local actions = require("airtable.actions")
local api = require("airtable.api")
local config = require("airtable.config")
local edit = require("airtable.edit")
local focus = require("airtable.focus")
local format = require("airtable.format")
local honcho = require("honcho")
local keys = require("airtable.keys")
local link = require("airtable.link")
local notify = require("airtable.notify")
local render = require("airtable.render")
local Snacks = require("snacks")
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

--- Patches the matcher instance's match method in place instead of wrapping it, since
--- Snacks drives matching through this exact object per picker.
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
			table.insert(sections, { "—", "AirtableEmpty" })
		else
			table.insert(sections, { text, resolve_hl(section.hl, i, text) })
		end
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

---Where the user is in the picker: the input or the list, and the list's cursor.
---@param snacks_picker snacks.Picker
---@return AirtableFocus
local function picker_focus(snacks_picker)
	local in_list = vim.api.nvim_get_current_win() == snacks_picker.list.win.win
	local cursor = snacks_picker.list.cursor
	return {
		restore = function()
			if snacks_picker.closed then
				return
			end
			snacks_picker:focus(in_list and "list" or "input")
			if in_list then
				snacks_picker.list:view(cursor)
			end
		end,
	}
end

---The actions of a record in the picker by id: all but opening it keep the list open and
---give the focus back to where it was.
---@param snacks_picker snacks.Picker
---@param item snacks.picker.Item
---@param origin AirtableFocus
---@return table<string, HonchoItem> actions
---@return string[] order of the menu
local function item_actions(snacks_picker, item, origin)
	local record = item.record
	local function restore()
		focus.restore(origin)
	end
	local function updated(updated_record)
		apply_updated_record(snacks_picker, item, updated_record)
		restore()
	end
	local found = actions.record_actions(record, {
		origin = origin,
		before_open = function()
			snacks_picker:close()
		end,
	})
	local order = { "open", "open_split", "browser", "copy_url" }

	local selected = vim.tbl_map(function(chosen)
		return chosen.record
	end, snacks_picker:selected())
	if #selected > 0 then
		found.copy_urls = {
			icon = "\239\131\133",
			label = string.format("Copy %d URL%s", #selected, #selected == 1 and "" or "s"),
			color = "AirtableMenuCopy",
			action = function()
				actions.copy_records(selected, restore)
			end,
		}
		table.insert(order, "copy_urls")
	end
	table.insert(order, "comments")

	for _, entry in ipairs(config.options.buffer.editable or {}) do
		local id = actions.edit_id(entry.field)
		found[id] = edit.item(entry, function()
			if entry.type == "select" then
				edit.select(record, entry.field, updated, restore)
			elseif shown_in_buffer(entry.field) then
				snacks_picker:close()
				view.open(record.id, { focus_field = entry.field })
			else
				edit.text(record, entry.field, updated, origin)
			end
		end)
	end
	return found, order
end

---@param snacks_picker snacks.Picker
---@param item snacks.picker.Item
local function open_record_action_menu(snacks_picker, item)
	local origin = picker_focus(snacks_picker)
	local found, order = item_actions(snacks_picker, item, origin)
	local items = vim.tbl_map(function(id)
		return found[id]
	end, order)
	local editable = config.options.buffer.editable or {}
	if #editable > 0 then
		table.insert(items, honcho.separator("edit"))
	end
	for _, entry in ipairs(editable) do
		table.insert(items, found[actions.edit_id(entry.field)])
	end
	honcho.menu(actions.menu_title(item.record), items, {
		border_color = config.options.menu.border_color,
		on_cancel = function()
			focus.restore(origin)
		end,
	})
end

---The action menu of the record under the cursor.
---@param snacks_picker snacks.Picker
function M.open_menu(snacks_picker)
	local item = snacks_picker:current()
	if item then
		open_record_action_menu(snacks_picker, item)
	end
end

---@param snacks_picker snacks.Picker
---@param text string
local function set_title(snacks_picker, text)
	snacks_picker.title = text
	if snacks_picker.shown and not snacks_picker.closed then
		snacks_picker:update_titles()
	end
end

---A spinner in the title until `stop` is called, which sets the final title.
---@param snacks_picker snacks.Picker
---@param name string
---@return fun(count: integer?) stop
local function show_loading(snacks_picker, name)
	local timer = assert(vim.uv.new_timer())
	local stopped = false
	local function stop(count)
		if stopped then
			return
		end
		stopped = true
		timer:stop()
		if not timer:is_closing() then
			timer:close()
		end
		vim.schedule(function()
			if count == 0 then
				set_title(snacks_picker, name .. " · no records")
			else
				set_title(snacks_picker, count and string.format("%s · %d", name, count) or name)
			end
		end)
	end
	timer:start(
		0,
		80,
		vim.schedule_wrap(function()
			if snacks_picker.closed then
				stop()
				return
			end
			if not stopped then
				set_title(snacks_picker, name .. " " .. Snacks.util.spinner())
			end
		end)
	)
	return stop
end

---Opens the record, or hands its id and URL to `on_pick`.
---@param snacks_picker snacks.Picker
---@param record_id string
---@param on_pick fun(record_id: string, url: string)?
local function choose(snacks_picker, record_id, on_pick)
	snacks_picker:close()
	if not on_pick then
		view.open(record_id)
		return
	end
	actions.with_record_url(record_id, function(url)
		on_pick(record_id, url)
	end)
end

---Picker actions and keys for the `keys` option.
---@return table actions
---@return table win snacks `win` option
local function configured_keys()
	local picker_actions, input_keys, list_keys = {}, {}, {}
	for id, lhs in pairs(config.options.keys) do
		if keys.is_picker_id(id) and type(lhs) == "string" and lhs ~= "" then
			local name = "airtable_" .. id
			picker_actions[name] = function(p, item)
				if not item then
					return
				end
				local found = item_actions(p, item, picker_focus(p))
				if found[id] then
					found[id].action()
				end
			end
			input_keys[lhs] = { name, mode = { "i", "n" } }
			list_keys[lhs] = { name, mode = "n" }
		end
	end
	return picker_actions, { input = { keys = input_keys }, list = { keys = list_keys } }
end

---@class AirtablePickOpts
---@field on_pick fun(record_id: string, url: string)? Called instead of opening the action menu.

---@param picker AirtablePicker
---@param fetch_records fun(callback: fun(records: AirtableRecord[]?, err: AirtableError?))
---@param opts AirtablePickOpts?
---@return snacks.Picker
function M.pick(picker, fetch_records, opts)
	opts = opts or {}
	local snacks_picker ---@type snacks.Picker
	local stop_loading ---@type fun(count: integer?)
	local schema
	api.get_fields(function(fields)
		schema = fields
	end)

	local items ---@type table[]?
	local function on_records(records, err)
		if err then
			stop_loading()
			notify.error(err)
			vim.schedule(function()
				if not snacks_picker.closed then
					snacks_picker:close()
				end
			end)
			return
		end
		items = vim.tbl_map(function(record)
			return make_item(record, picker)
		end, records)
		if #records == 0 then
			stop_loading(0)
			notify.notify("No Records", string.format('no records for picker "%s"', picker.name), vim.log.levels.INFO)
			return
		end
		stop_loading(#records)
		vim.schedule(function()
			if not snacks_picker.closed then
				snacks_picker:find()
			end
		end)
	end

	local key_actions, key_win = configured_keys()
	snacks_picker = Snacks.picker.pick({
		title = picker.name,
		--- Shown at once, empty, so the spinner in the title is visible while loading:
		--- snacks otherwise waits show_delay (5 s) for a first item.
		show_empty = true,
		show_delay = 0,
		--- Otherwise closes on focus change when a sub-picker/edit window opens on top.
		auto_close = false,
		format = function(item)
			return make_display(item.record, picker)
		end,
		preview = make_previewer(picker.result_line, function()
			return schema
		end),
		actions = key_actions,
		win = key_win,
		--- No items while fetching; on_records re-runs it. No finder coroutine is left
		--- suspended: snacks errors when a picker closes on one.
		finder = function()
			return items or {}
		end,
		confirm = function(p, item)
			local record_id = link.find(p.input.filter.pattern or "")
			if record_id then
				choose(p, record_id, opts.on_pick)
			elseif item and opts.on_pick then
				choose(p, item.record.id, opts.on_pick)
			elseif item then
				open_record_action_menu(p, item)
			end
		end,
	})
	stop_loading = show_loading(snacks_picker, picker.name)
	fetch_records(on_records)

	patch_matcher_for_deep_search(snacks_picker)
	return snacks_picker
end

return M
