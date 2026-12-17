--- legolar.nvim is optional: when it is there, its layout engine does the arithmetic of the
--- pane layout, and must agree with the built-in one on what the record view needs.
local layout = require("airtable.pane_layout")
local borrowed = require("airtable.legolar_layout")

local function slot(id, wanted, opts)
	return vim.tbl_extend("force", { id = id, wanted = wanted, long = false }, opts or {})
end

local SCENARIOS = {
	{
		name = "everything fits",
		width = 80,
		height = 30,
		slots = { slot("a", 3), slot("b", 5, { long = true }) },
	},
	{
		name = "the focused pane opens in full, the others share what is left",
		width = 80,
		height = 31,
		slots = { slot("short", 3), slot("long1", 20, { long = true }), slot("long2", 20, { long = true }) },
		opts = { focus = "long1" },
	},
	{
		name = "a focused pane taller than the room takes it all",
		width = 80,
		height = 20,
		slots = { slot("a", 4), slot("big", 50, { long = true }) },
		opts = { focus = "big" },
	},
	{
		name = "the panes farthest from the focused one are left out first",
		width = 80,
		height = 17,
		slots = { slot("a", 1), slot("b", 1), slot("c", 8), slot("d", 1) },
		opts = { focus = "c" },
	},
	{
		name = "a folded pane is one row",
		width = 80,
		height = 30,
		slots = { slot("a", 6, { folded = true }), slot("b", 4) },
	},
	{
		name = "two columns",
		width = 140,
		height = 30,
		slots = { slot("a", 5), slot("b", 8, { long = true }), slot("c", 6), slot("d", 12, { long = true }) },
	},
	{
		name = "three columns, a pane too tall for its column",
		width = 200,
		height = 20,
		slots = { slot("a", 5), slot("b", 8), slot("c", 30, { long = true }), slot("d", 12), slot("e", 4), slot("f", 15, { long = true }) },
		opts = { focus = "c" },
	},
	{
		name = "a taller header",
		width = 120,
		height = 25,
		slots = { slot("a", 9), slot("b", 9), slot("c", 9) },
		opts = { header = 3 },
	},
}

local function keys(rect)
	return { rect.id, rect.row, rect.col, rect.width, rect.height, rect.hidden, rect.column, rect.unit }
end

describe("legolar layout engine", function()
	it("is only used when legolar.nvim is there", function()
		assert.equals(package.loaded["legolar.layout"] ~= nil or pcall(require, "legolar.layout"), borrowed.available())
	end)

	for _, scenario in ipairs(SCENARIOS) do
		it("agrees with the built-in one: " .. scenario.name, function()
			if not borrowed.available() then
				return
			end
			local ours = layout.compute(scenario.width, scenario.height, scenario.slots, vim.tbl_extend("force", scenario.opts or {}, { engine = "builtin" }))
			local theirs = layout.compute(scenario.width, scenario.height, scenario.slots, scenario.opts)
			assert.same(vim.tbl_map(keys, ours), vim.tbl_map(keys, theirs))
		end)
	end

	it("falls back to the built-in engine when legolar.nvim is missing", function()
		local saved = { layout = package.loaded["legolar.layout"], options = package.loaded["legolar.options"] }
		package.loaded["legolar.layout"], package.loaded["legolar.options"] = nil, nil
		local preload = package.preload["legolar.layout"]
		package.preload["legolar.layout"] = function()
			error("not installed")
		end
		local ok, rects = pcall(layout.compute, 80, 30, { slot("a", 3) })
		package.preload["legolar.layout"] = preload
		package.loaded["legolar.layout"], package.loaded["legolar.options"] = saved.layout, saved.options
		assert.is_true(ok)
		assert.equals(3, rects[1].height)
	end)
end)
