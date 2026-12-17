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

	it("has one column under stack_below, two under wide_from, else three", function()
		assert.same({ 1, 1, 2, 2, 3 }, {
			layout.columns_for(80),
			layout.columns_for(99),
			layout.columns_for(100),
			layout.columns_for(169),
			layout.columns_for(170),
		})
		assert.same({ 1, 2, 3 }, {
			layout.columns_for(120, { stack_below = 130 }),
			layout.columns_for(120, { stack_below = 100, wide_from = 130 }),
			layout.columns_for(120, { stack_below = 100, wide_from = 110 }),
		})
	end)

	it("cuts the panes, in order, into columns of the least tall tallest one", function()
		local slots = { slot("a", 5), slot("b", 3), slot("c", 8), slot("d", 7), slot("e", 5), slot("f", 15) }
		local rects, columns = layout.compute(180, 60, slots)
		rects = by_id(rects)
		assert.equals(3, columns)
		assert.same({ 1, 1, 1, 2, 2, 3 }, { rects.a.column, rects.b.column, rects.c.column, rects.d.column, rects.e.column, rects.f.column })
		assert.same({ 0, 60, 60, 60 }, { rects.a.col, rects.a.width, rects.d.col, rects.d.width })
		assert.same({ 120, 60 }, { rects.f.col, rects.f.width })
		assert.same({ 1, 1 + 5 + 2, 1, 1 + 7 + 2 }, { rects.a.row, rects.b.row, rects.d.row, rects.e.row })
		assert.equals(5, rects.a.height)
	end)

	it("uses fewer columns than panes, and one column when narrow", function()
		local rects, columns = layout.compute(180, 30, { slot("a", 2), slot("b", 2) })
		assert.equals(2, columns)
		assert.same({ 0, 90, 90 }, { by_id(rects).a.col, by_id(rects).a.width, by_id(rects).b.col })
		local narrow, narrow_columns = layout.compute(90, 30, { slot("a", 2), slot("b", 2) })
		assert.equals(1, narrow_columns)
		assert.is_true(by_id(narrow).b.row > by_id(narrow).a.row)
		assert.equals(90, by_id(narrow).b.width)
	end)

	it("gives each column its own room: the focused pane opens in full in its column only", function()
		local slots = { slot("a", 30, { long = true }), slot("b", 30, { long = true }) }
		local rects = by_id(layout.compute(120, 20, slots, { focus = "b" }))
		assert.equals(17, rects.b.height)
		assert.equals(17, rects.a.height)
		assert.equals(rects.a.row, rects.b.row)
	end)

	it("shows only the zoomed pane, in the whole window, and counts the others as hidden", function()
		local slots = { slot("a", 2), slot("b", 5), slot("c", 40) }
		local rects = by_id(layout.compute(180, 30, slots, { zoom = "b" }))
		assert.same({ 0, 0, 0 }, { rects.a.height, rects.c.height, rects.b.col })
		assert.same({ 5, 180, 1 }, { rects.b.height, rects.b.width, rects.b.row })
		local tall = by_id(layout.compute(180, 20, slots, { zoom = "c" }))
		assert.same({ 17, 180, 23 }, { tall.c.height, tall.c.width, tall.c.hidden })
	end)

	it("moves up and down along a column, left and right to the nearest pane of the next", function()
		local rects = { { id = "header", unit = 0 } }
		vim.list_extend(rects, (layout.compute(120, 30, {
			slot("a", 2),
			slot("b", 2),
			slot("c", 2),
		}, { stack_below = 100 })))
		assert.same({ 1, 1, 2 }, { rects[2].column, rects[3].column, rects[4].column })
		assert.equals("c", layout.neighbor(rects, "a", "l"))
		assert.equals("c", layout.neighbor(rects, "b", "l"))
		assert.equals("a", layout.neighbor(rects, "c", "h"))
		assert.is_nil(layout.neighbor(rects, "a", "h"))
		assert.is_nil(layout.neighbor(rects, "c", "l"))
		assert.equals("b", layout.neighbor(rects, "a", "j"))
		assert.equals("a", layout.neighbor(rects, "b", "k"))
		assert.is_nil(layout.neighbor(rects, "b", "j"))
		assert.is_nil(layout.neighbor(rects, "c", "j"))
		assert.equals("header", layout.neighbor(rects, "a", "k"))
		assert.equals("header", layout.neighbor(rects, "c", "k"))
		assert.equals("a", layout.neighbor(rects, "header", "j"))
	end)
end)
