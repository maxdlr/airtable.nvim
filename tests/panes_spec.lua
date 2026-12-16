local helpers = require("tests.helpers")
local panes = require("airtable.panes")

local function summary(list)
	return vim.tbl_map(function(pane)
		return { id = pane.id, title = pane.title, keys = pane.keys, half = pane.half, long = pane.long }
	end, list)
end

describe("panes", function()
	local notified, restore

	before_each(function()
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
	end)

	it("groups the fields by facts only: editable or not, short or long", function()
		helpers.setup()
		assert.same({
			{ id = "header", title = "", keys = { "title" }, half = false, long = false },
			{ id = "editable", title = "Editable", keys = { "status", "pr_link", "estimate" }, half = false, long = false },
			{ id = "editable_text", title = "Description", keys = { "description" }, half = false, long = true },
			{ id = "read_only_text", title = "Notes", keys = { "notes" }, half = false, long = true },
			{ id = "comments", title = "Comments", keys = {}, half = false, long = false },
		}, summary(panes.resolve(helpers.SCHEMA)))
	end)

	it("puts read-only short fields in their own pane and skips empty groups", function()
		helpers.setup({ buffer = { editable = { { field = "Title", type = "text" } } } })
		local ids = vim.tbl_map(function(pane)
			return pane.id
		end, panes.resolve(helpers.SCHEMA))
		assert.same({ "header", "read_only", "read_only_text", "comments" }, ids)
	end)

	it("follows buffer.layout, the leftovers in a last Other pane", function()
		helpers.setup({
			buffer = {
				layout = {
					{ title = "Ticket", fields = { "Status", "Estimate" }, width = "half" },
					{ comments = true, title = "Talk" },
					{ fields = { "Description" } },
				},
			},
		})
		assert.same({}, notified)
		assert.same({
			{ id = "header", title = "", keys = { "title" }, half = false, long = false },
			{ id = "pane1", title = "Ticket", keys = { "status", "estimate" }, half = true, long = false },
			{ id = "comments", title = "Talk", keys = {}, half = false, long = false },
			{ id = "pane3", title = "Description", keys = { "description" }, half = false, long = true },
			{ id = "other", title = "Other", keys = { "pr_link", "notes" }, half = false, long = true },
		}, summary(panes.resolve(helpers.SCHEMA)))
	end)

	it("warns about unknown fields and fields in two panes, and skips them", function()
		helpers.setup({
			buffer = {
				layout = {
					{ title = "A", fields = { "Status", "Nope" } },
					{ title = "B", fields = { "Status", "Notes" }, width = "wide" },
				},
			},
		})
		local messages = vim.tbl_map(function(n)
			return n.message
		end, notified)
		assert.is_truthy(vim.iter(messages):find(function(m)
			return m:find('"Nope" is not in "buffer.fields"', 1, true)
		end))
		assert.is_truthy(vim.iter(messages):find(function(m)
			return m:find('"Status" is already in pane 1', 1, true)
		end))
		assert.is_truthy(vim.iter(messages):find(function(m)
			return m:find('width "wide"', 1, true)
		end))
		local resolved = panes.resolve(helpers.SCHEMA)
		assert.same({ "status" }, resolved[2].keys)
		assert.same({ "notes" }, resolved[3].keys)
		assert.equals("comments", resolved[#resolved].id)
	end)
end)
