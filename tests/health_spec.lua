local helpers = require("tests.helpers")

describe("airtable.health", function()
	local health, installed, env

	---@param items AirtableHealthItem[]
	---@param status string
	---@param fragment string
	---@return boolean
	local function has(items, status, fragment)
		for _, item in ipairs(items) do
			if item.status == status and item.message:find(fragment, 1, true) then
				return true
			end
		end
		return false
	end

	before_each(function()
		health = require("airtable.health")
		helpers.setup()
		installed = { ["plenary.curl"] = true, snacks = true, ["prs.hover"] = true }
		env = { AIRTABLE_TOKEN = "never-printed" }
		health.has_module = function(name)
			return installed[name] == true
		end
		health.executable = function()
			return 1
		end
		health.getenv = function(name)
			return env[name]
		end
	end)

	it("reports everything healthy on a good install", function()
		local items = health.collect()
		assert.is_true(has(items, "ok", "Neovim"))
		assert.is_true(has(items, "ok", "plenary.nvim found"))
		assert.is_true(has(items, "ok", "`curl` found"))
		assert.is_true(has(items, "ok", "snacks.nvim found"))
		assert.is_true(has(items, "ok", "honcho.nvim found"))
		assert.is_true(has(items, "ok", "AIRTABLE_TOKEN is set"))
		assert.is_true(has(items, "ok", "configuration is valid"))
	end)

	it("never puts the token value in a message", function()
		for _, item in ipairs(health.collect()) do
			assert.is_nil(item.message:find("never-printed", 1, true))
		end
	end)

	it("errors on missing required dependencies and the token", function()
		installed = {}
		env = {}
		health.executable = function()
			return 0
		end
		local items = health.collect()
		assert.is_true(has(items, "error", "plenary.nvim not found"))
		assert.is_true(has(items, "error", "`curl` not found"))
		assert.is_true(has(items, "error", "snacks.nvim not found"))
		assert.is_true(has(items, "error", "AIRTABLE_TOKEN is not set"))
		assert.is_true(has(items, "info", "prs.nvim not found"))
		assert.is_true(has(items, "info", "legolar.nvim not found"))
	end)

	it("tells when legolar.nvim does the pane layout", function()
		installed["legolar.layout"] = true
		assert.is_true(has(health.collect(), "ok", "legolar.nvim found"))
	end)

	it("errors on an incomplete configuration", function()
		local notified, restore = helpers.capture_notifications()
		require("airtable.config").setup({ default_filter = "Nope" })
		restore()
		assert.is_true(#notified > 0)
		local items = health.collect()
		assert.is_true(has(items, "error", "`base_id` is not set"))
		assert.is_true(has(items, "error", "`table_name` is not set"))
		assert.is_true(has(items, "error", "`default_filter` \"Nope\" matches no picker"))
	end)

	it("warns about an editable field that no pane of the record shows", function()
		assert.is_false(has(health.collect(), "warn", "is not in `buffer.fields`"))
		helpers.setup({
			buffer = {
				editable = {
					{ field = "Title", type = "text" },
					{ field = "LOE (Jours)", type = "text" },
				},
			},
		})
		local items = health.collect()
		assert.is_true(has(items, "warn", '"LOE (Jours)" is not in `buffer.fields`'))
		assert.is_false(has(items, "warn", '"Title"'))
		assert.is_true(has(items, "ok", "configuration is valid"))
	end)

	it("reports through vim.health", function()
		local started
		local real = vim.health
		vim.health = {
			start = function(name)
				started = name
			end,
			ok = function() end,
			warn = function() end,
			error = function() end,
			info = function() end,
		}
		local ok, err = pcall(health.check)
		vim.health = real
		assert(ok, err)
		assert.equals("airtable", started)
	end)
end)
