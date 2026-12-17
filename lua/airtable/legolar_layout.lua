--- The pane layout of legolar.nvim (its pure `layout.compute`, `panes` preset) behind the
--- same interface as `airtable.pane_layout.compute`: slots in, rectangles out. legolar is
--- optional: without it (or before Neovim 0.11) `available()` is false and the
--- built-in engine of airtable.pane_layout does the work.
---
--- Only the arithmetic is borrowed. The windows stay the record view's own.

local M = {}

---@return table? legolar.layout
---@return table? legolar.options
local function modules()
	if vim.fn.has("nvim-0.11") ~= 1 then
		return nil
	end
	local ok_layout, layout = pcall(require, "legolar.layout")
	local ok_options, options = pcall(require, "legolar.options")
	if ok_layout and ok_options and type(layout.compute) == "function" and type(layout.col) == "function" and type(options.resolve) == "function" then
		return layout, options
	end
end

---@return boolean
function M.available()
	return modules() ~= nil
end

---@param slots AirtablePaneSlot[]
---@return table[] legolar panes
local function panes_of(slots)
	return vim.tbl_map(function(slot)
		return {
			id = slot.id,
			height = math.max(1, slot.wanted),
			folded = slot.folded == true or nil,
			--- A long pane shares the rows the short ones leave (`spare_rows = "short_first"`).
			grow = slot.long and not slot.folded or nil,
		}
	end, slots)
end

---Same as `pane_layout.compute`, borrowing legolar's engine. The columns are the built-in
---ones (`columns`: the slots of each); legolar lays out what is in them.
---@param width integer
---@param height integer
---@param columns AirtablePaneSlot[][] the panes of each column, in order
---@param opts AirtablePaneLayoutOptions
---@return AirtablePaneRect[]? rects in the order of the slots, nil when legolar is not there
function M.compute(width, height, columns, opts)
	local layout, options = modules()
	if not layout then
		return nil
	end
	local resolved = options.resolve({ preset = "panes", stack_below = 0, min_width = 1 })
	if not resolved then
		return nil
	end
	local tree
	if #columns == 1 then
		tree = layout.col(panes_of(columns[1]))
	else
		tree = layout.row(vim.tbl_map(function(column)
			return layout.col(panes_of(column))
		end, columns))
	end
	local result = layout.compute(tree, resolved, {
		width = width,
		height = height,
		top = opts.header or 1,
		focus = opts.focus,
	})
	local wanted, place = {}, {}
	for index, column in ipairs(columns) do
		for unit, slot in ipairs(column) do
			wanted[slot.id], place[slot.id] = slot.wanted, { column = index, unit = unit }
		end
	end
	local rects = {}
	for _, rect in ipairs(result.rects) do
		if rect.kind == "pane" and place[rect.id] then
			local shown = rect.float and rect.inner_height > 0
			rects[rect.id] = {
				id = rect.id,
				row = rect.row,
				col = rect.col,
				width = rect.width,
				height = shown and rect.inner_height or 0,
				hidden = shown and math.max(0, wanted[rect.id] - rect.inner_height) or wanted[rect.id],
				column = place[rect.id].column,
				unit = place[rect.id].unit,
			}
		end
	end
	local list = {}
	for index, column in ipairs(columns) do
		for unit, slot in ipairs(column) do
			table.insert(
				list,
				rects[slot.id] or {
					id = slot.id,
					row = opts.header or 1,
					col = 0,
					width = width,
					height = 0,
					hidden = slot.wanted,
					column = index,
					unit = unit,
				}
			)
		end
	end
	return list
end

return M
