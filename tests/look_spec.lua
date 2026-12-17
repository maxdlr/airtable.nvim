local helpers = require("tests.helpers")
local render = require("airtable.render")
local style = require("airtable.style")
local ui = require("airtable.ui")

local function hl(name)
	return vim.api.nvim_get_hl(0, { name = name, link = false })
end

describe("highlight groups", function()
	it("link every menu and value color to a theme group, overridable", function()
		for _, group in ipairs({
			"AirtableMenuNavigate",
			"AirtableMenuEdit",
			"AirtableMenuBrowser",
			"AirtableMenuCopy",
			"AirtableMenuMuted",
			"AirtableEmpty",
			"AirtableValue1",
			"AirtableValue7",
		}) do
			local raw = vim.api.nvim_get_hl(0, { name = group })
			assert.is_truthy(raw.link, group .. " is not linked")
			assert.is_true(raw.default, group .. " is not a default")
		end
		assert.equals("AirtableMenuNavigate", style.MENU.navigate)
	end)

	it("keeps a group the user already defined", function()
		vim.api.nvim_set_hl(0, "AirtableMenuCopy", { fg = "#123456" })
		style.setup_highlights()
		assert.equals(0x123456, hl("AirtableMenuCopy").fg)
		vim.api.nvim_set_hl(0, "AirtableMenuCopy", { link = "String", default = true })
	end)

	it("makes the rule faint like Comment and the section header bold like Title", function()
		vim.api.nvim_set_hl(0, "Comment", { fg = "#445566", italic = true })
		vim.api.nvim_set_hl(0, "Title", { fg = "#aa0000" })
		vim.api.nvim_set_hl(0, "AirtableRule", {})
		vim.api.nvim_set_hl(0, "AirtableSection", {})
		style.setup_highlights()
		assert.equals(0x445566, hl("AirtableRule").fg)
		assert.is_falsy(hl("AirtableRule").italic)
		assert.equals(0xaa0000, hl("AirtableSection").fg)
		assert.is_true(hl("AirtableSection").bold)
	end)

	it("recreates them after a colorscheme change", function()
		vim.cmd("highlight clear")
		vim.api.nvim_exec_autocmds("ColorScheme", {})
		assert.is_truthy(vim.api.nvim_get_hl(0, { name = "AirtableValue3" }).link)
	end)

	it("colors a value without an Airtable color from a group, and pills it", function()
		assert.matches("^AirtableValue%d$", style.color_for_value("Ann"))
		vim.api.nvim_set_hl(0, "AirtableValue1", { fg = "#7aa2f7" })
		local chunks = ui.pill("Ann", "AirtableValue1")
		assert.equals(3, #chunks)
		assert.equals(" Ann ", chunks[2][1])
		assert.equals("#7aa2f7", ("#%06x"):format(hl(chunks[2][2]).bg))
		vim.api.nvim_set_hl(0, "AirtableValue1", { link = "Function", default = true })
	end)

	it("draws a pill as plain text for a group without a foreground", function()
		vim.api.nvim_set_hl(0, "AirtableNoFg", {})
		assert.same({ { " x ", "Normal" } }, ui.pill("x", "AirtableNoFg"))
	end)
end)

describe("record view styles", function()
	it("links the new groups to theme groups, overridable", function()
		for _, group in ipairs({
			"AirtableLabel",
			"AirtableBar",
			"AirtableCue",
			"AirtablePerson",
			"AirtableMention",
			"AirtableThread",
			"AirtableDone",
			"AirtableBorder",
			"AirtableBorderActive",
		}) do
			local raw = vim.api.nvim_get_hl(0, { name = group })
			assert.is_truthy(raw.link, group .. " is not linked")
			assert.is_true(raw.default, group .. " is not a default")
		end
		assert.is_true(hl("AirtableMe").bold)
	end)

	it("takes a status icon and color from the picker table, then from the schema", function()
		helpers.setup({
			pickers = {
				{
					name = "P",
					result_line = { { field = "Status", hl = { { value = "Doing", color = "#FFBF5E" } } } },
					result_line_prefix = {
						{ { icon = "X", color = "#112233" }, { field = "Status", value = "Todo" } },
						{ "Y", { field = "Status", value = { "Done", "Closed" } } },
					},
				},
			},
		})
		local info = helpers.SCHEMA.Status
		assert.same({ icon = "X", color = "#112233" }, style.status("Status", "Todo", info))
		assert.same({ icon = nil, color = "#FFBF5E" }, style.status("Status", "Doing", info))
		assert.equals("Y", style.status("Status", "Closed", info).icon)
		assert.matches("^AirtableValue%d$", style.status("Status", "Unknown", info).color)
		assert.equals("#20C933", style.status("Status", "Other", {
			choices = { { name = "Other", color = "greenBright" } },
		}).color)
	end)
end)

describe("record layout look", function()
	before_each(function()
		helpers.setup()
	end)

	local function marks_with(layout, key)
		return vim.tbl_filter(function(m)
			return m.opts[key] ~= nil
		end, layout.extmarks)
	end

	it("puts a faint rule under the last text of every section but the last", function()
		local layout = render.layout(helpers.record({ Title = "T", Status = "Todo", Description = "Body", Notes = "N" }), {
			schema = helpers.SCHEMA,
		})
		local rules = marks_with(layout, "virt_lines")
		assert.equals(#layout.sections - 1, #rules)
		for i, rule in ipairs(rules) do
			assert.equals("AirtableRule", rule.opts.virt_lines[1][1][2])
			assert.is_true(rule.line < layout.sections[i + 1].row)
			local overlay = vim.tbl_filter(function(m)
				return m.line == rule.line and m.opts.virt_text_pos == "overlay"
			end, layout.extmarks)
			assert.is_true(layout.lines[rule.line + 1] ~= "" or #overlay > 0)
		end
	end)

	it("adds no line to the text: the rules are virtual", function()
		local record = helpers.record({ Title = "T", Description = "Body" })
		local lines = render.layout(record, {}).lines
		assert.is_nil(table.concat(lines, "\n"):find("─", 1, true))
	end)

	it("styles section headers and empty values", function()
		local layout = render.layout(helpers.record({ Title = "T", Description = "Body" }), {})
		local groups = vim.tbl_map(function(m)
			return m.opts.hl_group
		end, marks_with(layout, "hl_group"))
		assert.is_true(vim.tbl_contains(groups, "AirtableSection"))
		assert.is_true(vim.tbl_contains(groups, "AirtableEmpty"))
	end)

	it("shows when the record was updated if the table has a last-modified field", function()
		local schema = vim.deepcopy(helpers.SCHEMA)
		schema.Modified = { type = "lastModifiedTime" }
		local stamp = os.date("!%Y-%m-%dT%H:%M:%S.000Z", os.time() - 2 * 86400)
		local layout = render.layout(helpers.record({ Title = "T", Modified = stamp }), { schema = schema })
		local mark = vim.tbl_filter(function(m)
			return m.line == 1 and m.opts.virt_text
		end, layout.extmarks)[1]
		assert.equals("updated 2d ago", mark.opts.virt_text[1][1])
		assert.equals("Comment", mark.opts.virt_text[1][2])
	end)

	it("shows nothing about updates without such a field", function()
		local layout = render.layout(helpers.record({ Title = "T" }), { schema = helpers.SCHEMA })
		local mark = vim.tbl_filter(function(m)
			return m.line == 1 and m.opts.virt_text
		end, layout.extmarks)[1]
		assert.is_nil(mark)
	end)
end)
