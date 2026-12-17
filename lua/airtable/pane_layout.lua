--- Where the record view's panes go. Pure: sizes in, rectangles out, in cells of the
--- host window. The header is one borderless row on top; every pane below it is a float
--- with a border, so its outer height is its inner height + 2.

local M = {}

M.BORDER = 2
M.HEADER = 1

M.STACK_BELOW = 100
M.WIDE_FROM = 170

---@class AirtablePaneSlot
---@field id string
---@field wanted integer screen rows that show all of it
---@field long boolean shares the room left once the short panes are sized
---@field folded boolean? one row, whatever the room

---@class AirtablePaneRect
---@field id string
---@field row integer 0-based, in the host window, border included
---@field col integer
---@field width integer border included
---@field height integer inner rows, 0 when the pane is left out for lack of room
---@field hidden integer rows of the pane cut off (its `+N lines`)
---@field column integer its column, from 1 (the header is 0)
---@field unit integer its place in its column, from 1

---@param slot AirtablePaneSlot
---@return integer
local function wanted_of(slot)
	return slot.folded and 1 or math.max(1, slot.wanted)
end

---@param units AirtablePaneSlot[][]
---@param room integer rows under the header
---@param focus string?
---@return integer[] inner heights, 0 for a unit left out
local function allocate(units, room, focus)
	local wanted, long, focused = {}, {}, nil
	local total = 0
	for i, unit in ipairs(units) do
		wanted[i], long[i] = 1, false
		for _, slot in ipairs(unit) do
			wanted[i] = math.max(wanted[i], wanted_of(slot))
			long[i] = long[i] or (slot.long and not slot.folded)
			if slot.id == focus then
				focused = i
			end
		end
		total = total + wanted[i] + M.BORDER
	end
	local heights = {}
	if total <= room then
		for i = 1, #units do
			heights[i] = wanted[i]
		end
		return heights
	end
	if focused and wanted[focused] + M.BORDER >= room then
		for i = 1, #units do
			heights[i] = i == focused and math.max(1, room - M.BORDER) or 0
		end
		return heights
	end

	local shown, need = {}, 0
	for i = 1, #units do
		shown[i] = true
		heights[i] = i == focused and wanted[i] or 1
		need = need + heights[i] + M.BORDER
	end
	while need > room do
		local far, distance
		for i = #units, 1, -1 do
			if shown[i] and i ~= focused then
				local d = focused and math.abs(i - focused) or i
				if not distance or d > distance then
					far, distance = i, d
				end
			end
		end
		if not far then
			break
		end
		shown[far] = false
		need = need - heights[far] - M.BORDER
		heights[far] = 0
	end

	local left = room - need
	for i = 1, #units do
		if left > 0 and shown[i] and i ~= focused and not long[i] then
			local grow = math.min(left, wanted[i] - heights[i])
			heights[i] = heights[i] + grow
			left = left - grow
		end
	end
	local grew = true
	while left > 0 and grew do
		grew = false
		for i = 1, #units do
			if left > 0 and shown[i] and long[i] and heights[i] < wanted[i] then
				heights[i] = heights[i] + 1
				left = left - 1
				grew = true
			end
		end
	end
	return heights
end

---@class AirtablePaneLayoutOptions
---@field focus string? the pane of the cursor: it opens in full
---@field stack_below integer? width under which there is one column
---@field wide_from integer? width from which there are three columns, else two
---@field header integer? rows of the header, default `HEADER`
---@field zoom string? the only pane shown, in the whole window
---@field engine 'builtin'? `'builtin'`: never borrow legolar.nvim's arithmetic

---How many columns a window of `width` cells has.
---@param width integer
---@param opts AirtablePaneLayoutOptions?
---@return integer
function M.columns_for(width, opts)
	opts = opts or {}
	if width < (opts.stack_below or M.STACK_BELOW) then
		return 1
	end
	return width >= (opts.wide_from or M.WIDE_FROM) and 3 or 2
end

---Cuts the panes, in order, into `count` runs of the least tall tallest column; on a tie,
---the first columns take the most panes.
---@param slots AirtablePaneSlot[]
---@param count integer
---@return AirtablePaneSlot[][] columns, none empty
local function partition(slots, count)
	local n = #slots
	count = math.max(1, math.min(count, n))
	local sums = { [0] = 0 }
	for i, slot in ipairs(slots) do
		sums[i] = sums[i - 1] + wanted_of(slot) + M.BORDER
	end
	--- best[k][i]: the least tallest column of the first i panes in k columns.
	local best, cut = { [0] = {} }, {}
	for k = 1, count do
		best[k], cut[k] = {}, {}
		for i = k, n do
			local first, last = k - 1, i - 1
			if k == 1 then
				first, last = 0, 0
			end
			for j = first, last do
				local before = k == 1 and 0 or best[k - 1][j]
				if before then
					local tallest = math.max(before, sums[i] - sums[j])
					if best[k][i] == nil or tallest <= best[k][i] then
						best[k][i], cut[k][i] = tallest, j
					end
				end
			end
		end
	end
	local columns, i = {}, n
	for k = count, 1, -1 do
		local j = cut[k][i] or 0
		columns[k] = vim.list_slice(slots, j + 1, i)
		i = j
	end
	return columns
end

---@param width integer host window width
---@param height integer host window height
---@param slots AirtablePaneSlot[] the panes under the header, in order
---@param opts AirtablePaneLayoutOptions?
---@return AirtablePaneRect[] rects in the order of the slots
---@return integer columns
function M.compute(width, height, slots, opts)
	opts = opts or {}
	local header = opts.header or M.HEADER
	local room = height - header
	local rects = {}

	if opts.zoom then
		for _, slot in ipairs(slots) do
			local zoomed = slot.id == opts.zoom
			table.insert(rects, {
				id = slot.id,
				row = header,
				col = 0,
				width = width,
				height = zoomed and math.max(1, math.min(slot.wanted, room - M.BORDER)) or 0,
				hidden = zoomed and math.max(0, slot.wanted - math.max(1, room - M.BORDER)) or slot.wanted,
				column = 1,
				unit = #rects + 1,
			})
		end
		return rects, 1
	end

	local columns = partition(slots, M.columns_for(width, opts))
	if opts.engine ~= "builtin" then
		local borrowed = require("airtable.legolar_layout").compute(width, height, columns, opts)
		if borrowed then
			return borrowed, #columns
		end
	end
	local by_id = {}
	for index, column in ipairs(columns) do
		--- As wide as each other, the last one takes what is left (like legolar's rows).
		local each = math.floor(width / #columns)
		local left = (index - 1) * each
		local right = index == #columns and width or index * each
		local units = vim.tbl_map(function(slot)
			return { slot }
		end, column)
		local heights = allocate(units, room, opts.focus)
		local row = header
		for i, slot in ipairs(column) do
			local inner = heights[i]
			by_id[slot.id] = {
				id = slot.id,
				row = row,
				col = left,
				width = right - left,
				height = inner,
				hidden = inner > 0 and math.max(0, slot.wanted - inner) or slot.wanted,
				column = index,
				unit = i,
			}
			if inner > 0 then
				row = row + inner + M.BORDER
			end
		end
	end
	for _, slot in ipairs(slots) do
		table.insert(rects, by_id[slot.id])
	end
	return rects, #columns
end

---@param text string
---@param width integer
---@return integer rows the text takes wrapped at `width`
function M.wrapped_rows(text, width)
	local cells = vim.fn.strdisplaywidth(text)
	return math.max(1, math.ceil(cells / math.max(1, width)))
end

---The pane a move leads to: up and down go along a column, left and right to the
---nearest pane of the next column. Nil at the edge; up from the first pane of a column
---goes to the header.
---@param rects AirtablePaneRect[] in order, the header first
---@param id string
---@param direction 'h'|'j'|'k'|'l'
---@return string?
function M.neighbor(rects, id, direction)
	local current
	for _, rect in ipairs(rects) do
		if rect.id == id then
			current = rect
		end
	end
	if not current then
		return nil
	end
	local function in_column(column)
		return vim.tbl_filter(function(rect)
			return rect.column == column and rect.id ~= "header"
		end, rects)
	end
	if current.id == "header" then
		return direction == "j" and (in_column(1)[1] or {}).id or nil
	end
	if direction == "j" or direction == "k" then
		local column = in_column(current.column)
		local at = current.unit + (direction == "j" and 1 or -1)
		if at < 1 then
			return "header"
		end
		return column[at] and column[at].id or nil
	end
	local target = in_column(current.column + (direction == "l" and 1 or -1))
	local nearest, distance
	for _, rect in ipairs(target) do
		local gap = math.abs(rect.row - current.row)
		if not distance or gap < distance then
			nearest, distance = rect, gap
		end
	end
	return nearest and nearest.id or nil
end

return M
