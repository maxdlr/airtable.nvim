local helpers = require("tests.helpers")
local config = require("airtable.config")

describe("config", function()
	local notified, restore
	before_each(function()
		notified, restore = helpers.capture_notifications()
	end)
	after_each(function()
		restore()
	end)

	it("defaults autosave to on with a 1000ms debounce", function()
		config.setup({ base_id = "app", table_name = "T" })
		assert.are.same({ enabled = true, debounce_ms = 1000 }, config.options.buffer.autosave)
		assert.are.equal(0, #notified)
	end)

	it("rejects invalid autosave values and falls back to defaults", function()
		config.setup({
			base_id = "app",
			table_name = "T",
			buffer = { autosave = { enabled = "yes", debounce_ms = -1 } },
		})
		assert.are.same({ enabled = true, debounce_ms = 1000 }, config.options.buffer.autosave)
		assert.are.equal(2, #notified)
	end)

	it("distinguishes inline (text) from picker (select) editable fields", function()
		helpers.setup()
		assert.is_true(config.is_inline_editable("Description"))
		assert.is_false(config.is_inline_editable("Status"))
		assert.is_false(config.is_inline_editable("Notes"))
		assert.are.equal("select", config.editable_entry("Status").type)
	end)

	it("accepts relative dates and checks result_line date formats too", function()
		config.setup({
			base_id = "app",
			table_name = "T",
			buffer = { fields = { { key = "title", field = "Title" }, { key = "seen", field = "Seen", date_format = "relative" } } },
			pickers = { { name = "All", result_line = { { field = "Seen", date_format = "yesterday" } } } },
		})
		assert.are.equal(1, #notified)
		assert.matches('result_line "Seen" has invalid date_format "yesterday"', notified[1].message)
	end)

	it("accepts buffer.header and drops a malformed one with an error", function()
		config.setup({
			base_id = "app",
			table_name = "T",
			buffer = { header = { chip = "Status", cues = { "Priority" } } },
		})
		assert.same({ chip = "Status", cues = { "Priority" } }, config.options.buffer.header)
		assert.are.equal(0, #notified)
		config.setup({ base_id = "app", table_name = "T", buffer = { header = { cues = { 3 } } } })
		assert.is_nil(config.options.buffer.header)
		assert.are.equal(1, #notified)
	end)

	it("keeps editable fields that the buffer doesn't show, without a warning", function()
		config.setup({
			base_id = "app",
			table_name = "T",
			buffer = { editable = { { field = "LOE", type = "text" } } },
		})
		assert.are.equal(0, #notified)
		assert.are.equal("text", config.editable_entry("LOE").type)
	end)
end)
