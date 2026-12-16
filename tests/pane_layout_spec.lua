local layout = require("airtable.pane_layout")

local function slot(id, wanted, opts)
	return vim.tbl_extend("force", { id = id, wanted = wanted, long = false, half = false }, opts or {})
end

local function by_id(rects)
	local out = {}
	for _, rect in ipairs(rects) do
		out[rect.id] = rect
	end
	return out
end

describe("pane layout", function()
	it("sizes every pane to its content when all fit, under the one-row header", function()
		local rects = by_id(layout.compute(80, 30, { slot("a", 3), slot("b", 5, { long = true }) }))
		assert.same({ row = 1, height = 3, hidden = 0 }, { row = rects.a.row, height = rects.a.height, hidden = rects.a.hidden })
		assert.equals(1 + 3 + 2, rects.b.row)
		assert.equals(5, rects.b.height)
	end)

	it("opens the focused pane in full; short panes keep their rows, long ones share the rest", function()
		local slots = { slot("short", 3), slot("long1", 20, { long = true }), slot("long2", 20, { long = true }) }
		local rects = by_id(layout.compute(80, 31, slots, { focus = "long1" }))
		assert.equals(3, rects.short.height)
		assert.equals(20, rects.long1.height)
		assert.equals(0, rects.long1.hidden)
		--- 30 rows under the header: 5 for short, 22 for long1, 3 for long2 (one inner row).
		assert.equals(1, rects.long2.height)
		assert.equals(19, rects.long2.hidden)
	end)

	it("lets a focused pane taller than the room take it all", function()
		local rects = by_id(layout.compute(80, 20, { slot("a", 4), slot("big", 50, { long = true }) }, { focus = "big" }))
		assert.equals(0, rects.a.height)
		assert.equals(17, rects.big.height)
		assert.equals(33, rects.big.hidden)
	end)

	it("leaves out the panes farthest from the focused one first", function()
		local slots = { slot("a", 1), slot("b", 1), slot("c", 8), slot("d", 1) }
		local rects = by_id(layout.compute(80, 1 + 3 + 10 + 3, slots, { focus = "c" }))
		assert.equals(0, rects.a.height)
		assert.equals(8, rects.c.height)
		assert.is_true(rects.b.height > 0 or rects.d.height > 0)
	end)

	it("folds a pane to one row whatever the room", function()
		local rects = by_id(layout.compute(80, 30, { slot("a", 6, { folded = true }) }))
		assert.equals(1, rects.a.height)
		assert.equals(5, rects.a.hidden)
	end)

	it("puts two consecutive half panes side by side, and stacks them under stack_below", function()
		local slots = { slot("a", 2, { half = true }), slot("b", 4, { half = true }), slot("c", 1) }
		local rects, stacked = layout.compute(120, 30, slots, { stack_below = 100 })
		rects = by_id(rects)
		assert.is_false(stacked)
		assert.equals(rects.a.row, rects.b.row)
		assert.same({ 0, 60, 60, 60 }, { rects.a.col, rects.a.width, rects.b.col, rects.b.width })
		assert.equals(4, rects.a.height)
		assert.equals(rects.a.row + 4 + 2, rects.c.row)

		local narrow, is_stacked = layout.compute(90, 30, slots, { stack_below = 100 })
		narrow = by_id(narrow)
		assert.is_true(is_stacked)
		assert.equals(90, narrow.a.width)
		assert.is_true(narrow.b.row > narrow.a.row)
	end)

	it("moves up and down by row of panes, left and right inside a row", function()
		local rects = { { id = "header", unit = 0 } }
		vim.list_extend(rects, (layout.compute(120, 30, {
			slot("a", 2, { half = true }),
			slot("b", 2, { half = true }),
			slot("c", 2),
		}, { stack_below = 100 })))
		assert.equals("b", layout.neighbor(rects, "a", "l"))
		assert.equals("a", layout.neighbor(rects, "b", "h"))
		assert.is_nil(layout.neighbor(rects, "a", "h"))
		assert.equals("c", layout.neighbor(rects, "b", "j"))
		assert.equals("a", layout.neighbor(rects, "c", "k"))
		assert.equals("header", layout.neighbor(rects, "a", "k"))
		assert.equals("a", layout.neighbor(rects, "header", "j"))
		assert.is_nil(layout.neighbor(rects, "c", "j"))
	end)
end)
