--- Editing a field outside the record buffer: select fields from their choices, text
--- fields the buffer doesn't show in a compose float.

local api = require("airtable.api")
local autosave = require("airtable.autosave")
local compose = require("airtable.compose")
local config = require("airtable.config")
local format = require("airtable.format")
local honcho = require("honcho")
local notify = require("airtable.notify")
local render = require("airtable.render")
local style = require("airtable.style")

local M = {}

---@param entry AirtableEditableField
---@param action fun()
---@return HonchoItem
function M.item(entry, action)
	local select = entry.type == "select"
	return {
		icon = select and style.ICONS.edit_select or style.ICONS.edit_text,
		label = entry.name or (select and (entry.field .. "…") or ("Edit " .. entry.field)),
		color = style.MENU.edit,
		action = action,
	}
end

---@param record_id string
---@param fields table<string, any>
---@param summary string
---@param on_updated fun(record: AirtableRecord)
---@param done fun(ok: boolean)?
local function update(record_id, fields, summary, on_updated, done)
	api.update_record(record_id, fields, function(record, err)
		if done then
			done(err == nil)
		end
		if err then
			notify.error(err)
			return
		end
		notify.notify("Updated", summary, vim.log.levels.INFO, { id = notify.LOADING_ID })
		on_updated(record)
	end)
end

---Picks from the field's choices, colored like in Airtable, the current value(s)
---preselected; several at once on a multiple select.
---@param record AirtableRecord
---@param field string
---@param on_updated fun(record: AirtableRecord)
---@param on_closed fun()? once the picker is gone, whether a value was picked or not
function M.select(record, field, on_updated, on_closed)
	api.get_fields(function(fields, err)
		if err then
			notify.error(err)
			return
		end
		local info = fields[field]
		if not info then
			notify.notify("Config Error", string.format('field "%s" not found', field), vim.log.levels.ERROR)
			return
		end
		if not info.choices or #info.choices == 0 then
			notify.notify("No Choices", string.format('field "%s" has no choices to pick from', field), vim.log.levels.INFO)
			return
		end
		local multi = info.type == "multipleSelects"
		local choices = vim.tbl_map(function(choice)
			return { value = choice.name, color = style.value_color(choice.color, choice.name) }
		end, info.choices)

		honcho.choose(field, choices, {
			multi = multi,
			selected = format.values(record.fields[field]),
			border_color = config.options.menu.border_color,
			on_close = on_closed,
		}, function(values)
			if not multi and #values == 0 then
				return
			end
			local value = multi and values or values[1]
			local summary = string.format('%s set to "%s"', field, table.concat(values, ", "))
			update(record.id, { [field] = value }, summary, on_updated)
		end)
	end)
end

---@param record AirtableRecord
---@param field string
---@param on_updated fun(record: AirtableRecord)
---@param origin AirtableFocus? where the cursor goes back to when the float closes
function M.text(record, field, on_updated, origin)
	api.get_fields(function(fields)
		local field_type = fields and fields[field] and fields[field].type
		local single_line = render.SINGLE_LINE_TYPES[field_type or ""] == true
		compose.open({
			key = record.id .. ":" .. field,
			title = field,
			origin = origin,
			lines = vim.split(format.field(record.fields[field]), "\n", { plain = true }),
			save = function(text, done)
				if single_line then
					text = text:gsub("\n", " ")
				end
				local value, coerce_err = autosave.coerce({ field = field, field_type = field_type }, text)
				if coerce_err then
					notify.notify("Invalid Value", coerce_err, vim.log.levels.ERROR)
					done(false)
					return
				end
				update(record.id, { [field] = value }, field .. " saved", on_updated, done)
			end,
		})
	end)
end

return M
