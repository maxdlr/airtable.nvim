local config = require("airtable.config")
local ui = require("airtable.ui")

local M = {}

---@class AirtableMenuItem
---@field label string
---@field icon string?
---@field color string? hex or highlight group for icon + label
---@field desc string? dimmed, after the label
---@field action fun()|false false: a separator / heading row

-- The list's sign/prefix gutter plus breathing room.
local PAD_X = 8
-- Prompt line, its separator, one spare row.
local PAD_Y = 3

---@param name string
---@return AirtableMenuItem
function M.separator(name)
	return { label = "─────────── " .. name, action = false }
end

-- The "select" preset defaults to 80-100 columns and 40% of the screen, far too big
-- for a handful of short rows: sized to the content instead.
---@param title string
---@param rows string[] display text of every row
---@param color string?
local function fit_layout(title, rows, color)
	local widest = vim.fn.strdisplaywidth(title) + 4
	for _, row in ipairs(rows) do
		widest = math.max(widest, vim.fn.strdisplaywidth(row))
	end
	local width = math.min(widest + PAD_X, math.max(20, vim.o.columns - 4))
	local height = math.min(#rows + PAD_Y, math.max(5, math.floor(vim.o.lines * 0.6)))

	local box = {
		width = width,
		min_width = width,
		max_width = width,
		height = height,
		min_height = height,
		max_height = height,
	}
	if color then
		local hl = ui.fg(color)
		box.wo = { winhighlight = "FloatBorder:" .. hl .. ",FloatTitle:" .. hl }
	end
	return { preset = "select", layout = box }
end

---@param chunks { [1]: string }[]
---@return string
local function chunks_text(chunks)
	return table.concat(vim.tbl_map(function(c)
		return c[1]
	end, chunks))
end

---@param title string
---@param items AirtableMenuItem[]
---@param opts { on_close: fun()? }? on_close: once the menu is gone, whatever was picked
function M.open(title, items, opts)
	opts = opts or {}
	local picker_items = {}
	for i, item in ipairs(items) do
		table.insert(picker_items, { idx = i, text = item.label .. " " .. (item.desc or ""), menu_item = item })
	end

	local function format(item)
		local entry = item.menu_item
		if entry.action == false then
			return { { entry.label, "Comment" } }
		end
		local hl = ui.fg(entry.color, "Normal")
		local chunks = {}
		if entry.icon then
			table.insert(chunks, { entry.icon .. "  ", hl })
		end
		table.insert(chunks, { entry.label, hl })
		if entry.desc then
			table.insert(chunks, { "  " .. entry.desc, "Comment" })
		end
		return chunks
	end

	local chosen
	Snacks.picker.pick({
		source = "airtable_menu",
		title = title,
		items = picker_items,
		layout = fit_layout(title, vim.tbl_map(function(item)
			return chunks_text(format(item))
		end, picker_items), config.options.menu.border_color),
		sort = { fields = { "score:desc", "idx" } },
		format = format,
		confirm = function(picker, item)
			if not item or item.menu_item.action == false then
				return
			end
			chosen = item.menu_item.action
			picker:close()
		end,
		on_close = function()
			vim.schedule(function()
				if chosen then
					chosen()
				elseif opts.on_close then
					opts.on_close()
				end
			end)
		end,
	})
end

---@class AirtableChoice
---@field value string
---@field color string? hex, shows a colored dot
---@field desc string?

-- <Tab> toggles, <CR> confirms the toggled set (or the current item when nothing is
-- toggled). `selected` values start toggled on, so untoggling one removes it.
---@param title string
---@param choices AirtableChoice[]
---@param opts { multi: boolean?, selected: string[]?, on_close: fun()? }
---@param on_done fun(values: string[]) not called when cancelled
function M.choose(title, choices, opts, on_done)
	local selected = {}
	for _, value in ipairs(opts.selected or {}) do
		selected[value] = true
	end

	local items = {}
	local current_idx
	for i, choice in ipairs(choices) do
		table.insert(items, { idx = i, text = choice.value, choice = choice })
		if not current_idx and selected[choice.value] then
			current_idx = i
		end
	end

	local function format(item)
		local choice = item.choice
		local chunks = {}
		if choice.color then
			table.insert(chunks, { "● ", ui.fg(choice.color) })
		end
		table.insert(chunks, { choice.value, selected[choice.value] and "Bold" or nil })
		if choice.desc then
			table.insert(chunks, { "  " .. choice.desc, "Comment" })
		end
		return chunks
	end

	local full_title = title .. (opts.multi and "  <Tab> toggle · <CR> apply" or "")
	local values
	Snacks.picker.pick({
		source = "airtable_choose",
		title = full_title,
		items = items,
		layout = fit_layout(full_title, vim.tbl_map(function(item)
			return chunks_text(format(item))
		end, items), config.options.menu.border_color),
		sort = { fields = { "score:desc", "idx" } },
		format = format,
		on_show = function(picker)
			if opts.multi then
				picker.list:set_selected(vim.tbl_filter(function(item)
					return selected[item.choice.value]
				end, items))
			elseif current_idx then
				picker.list:view(current_idx)
			end
		end,
		confirm = function(picker, item)
			if opts.multi then
				local chosen = picker:selected()
				-- Nothing toggled at all (not even the preselection): take the cursor item.
				if #chosen == 0 and next(selected) == nil and item then
					chosen = { item }
				end
				values = vim.tbl_map(function(i)
					return i.choice.value
				end, chosen)
			else
				values = item and { item.choice.value } or nil
			end
			picker:close()
		end,
		on_close = function()
			vim.schedule(function()
				if values then
					on_done(values)
				end
				if opts.on_close then
					opts.on_close()
				end
			end)
		end,
	})
end

return M
