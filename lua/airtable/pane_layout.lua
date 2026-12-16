--- Where the record view's panes go. Pure: sizes in, rectangles out, in cells of the
--- host window. The header is one borderless row on top; every pane below it is a float
--- with a border, so its outer height is its inner height + 2.

local M = {}

M.BORDER = 2
M.HEADER = 1

---@class AirtablePaneSlot
---@field id string
---@field wanted integer screen rows that show all of it
---@field long boolean shares the room left once the short panes are sized
---@field half boolean sits beside the next half pane, when the window is wide enough
---@field folded boolean? one row, whatever the room

---@class AirtablePaneRect
---@field id string
---@field row integer 0-based, in the host window, border included
---@field col integer
---@field width integer border included
---@field height integer inner rows, 0 when the pane is left out for lack of room
---@field hidden integer rows of the pane cut off (its `+N lines`)
---@field unit integer its row of panes, from 1 (the header is 0)

---@param slot AirtablePaneSlot
---@return integer
local function wanted_of(slot)
	return slot.folded and 1 or math.max(1, slot.wanted)
end

---Consecutive half panes go two by two on one row, unless the panes are stacked.
---@param slots AirtablePaneSlot[]
---@param stacked boolean
---@return AirtablePaneSlot[][]
local function rows_of(slots, stacked)
	local units, i = {}, 1
	while i <= #slots do
		local slot, nxt = slots[i], slots[i + 1]
		if not stacked and slot.half and nxt and nxt.half then
			table.insert(units, { slot, nxt })
			i = i + 2
		else
			table.insert(units, { slot })
			i = i + 1
		end
	end
	return units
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
---@field stack_below integer? width under which half panes stack

---@param width integer host window width
---@param height integer host window height
---@param slots AirtablePaneSlot[] the panes under the header, in order
---@param opts AirtablePaneLayoutOptions?
---@return AirtablePaneRect[] rects in the order of the slots
---@return boolean stacked
function M.compute(width, height, slots, opts)
	opts = opts or {}
	local stacked = width < (opts.stack_below or 100)
	local units = rows_of(slots, stacked)
	local heights = allocate(units, height - M.HEADER, opts.focus)
	local rects, row = {}, M.HEADER
	for i, unit in ipairs(units) do
		local inner = heights[i]
		local left_width = #unit == 2 and math.floor(width / 2) or width
		for k, slot in ipairs(unit) do
			table.insert(rects, {
				id = slot.id,
				row = row,
				col = k == 1 and 0 or left_width,
				width = k == 1 and left_width or (width - left_width),
				height = inner,
				hidden = inner > 0 and math.max(0, slot.wanted - inner) or slot.wanted,
				unit = i,
			})
		end
		if inner > 0 then
			row = row + inner + M.BORDER
		end
	end
	return rects, stacked
end

---@param text string
---@param width integer
---@return integer rows the text takes wrapped at `width`
function M.wrapped_rows(text, width)
	local cells = vim.fn.strdisplaywidth(text)
	return math.max(1, math.ceil(cells / math.max(1, width)))
end

---The pane a move leads to: up and down go from row to row, left and right between
---the two panes of a row. Nil at the edge.
---@param rects AirtablePaneRect[] in order, the header first
---@param id string
---@param direction 'h'|'j'|'k'|'l'
---@return string?
function M.neighbor(rects, id, direction)
	local index
	for i, rect in ipairs(rects) do
		if rect.id == id then
			index = i
		end
	end
	if not index then
		return nil
	end
	local unit = rects[index].unit
	if direction == "h" or direction == "l" then
		local other = rects[index + (direction == "l" and 1 or -1)]
		return other and other.unit == unit and other.id or nil
	end
	local wanted = unit + (direction == "j" and 1 or -1)
	for _, rect in ipairs(rects) do
		if rect.unit == wanted then
			return rect.id
		end
	end
	return nil
end

return M
