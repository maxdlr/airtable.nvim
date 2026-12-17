--- The record view's panes as labelled rows (render.layout with `rows = true`).
local helpers = require("tests.helpers")
local panes = require("tests.panes")
local api = require("airtable.api")
local regions = require("airtable.regions")
local render = require("airtable.render")
local view = require("airtable.view")

local SCHEMA = vim.deepcopy(helpers.SCHEMA)
SCHEMA.Reviewers = { type = "multipleCollaborators" }
SCHEMA.Priority = { type = "singleSelect", choices = { { name = "P2", color = "orangeBright" } } }
SCHEMA.Changed = { type = "dateTime" }

local FIELDS = {
	{ key = "title", field = "Title" },
	{ key = "Status", field = "Status" },
	{ key = "Priority", field = "Priority" },
	{ key = "Reviewers", field = "Reviewers" },
	{ key = "Last update", field = "Changed", date_format = "date" },
	{ key = "Feature Flag", field = "PR link" },
	{ key = "Description", field = "Description" },
	{ key = "Notes", field = "Notes" },
}

local JULIEN = { id = "usrJ", email = "j@example.com", name = "Julien" }
local SARAH = { id = "usrS", email = "s@example.com", name = "Sarah" }

---@param extmarks table[]
---@param row integer
---@return string[] highlight groups of the text marks of a row
local function groups_on(extmarks, row)
	local found = {}
	for _, mark in ipairs(extmarks) do
		if mark.line == row and mark.opts.hl_group then
			table.insert(found, mark.opts.hl_group)
		end
	end
	return found
end

describe("labelled rows", function()
	local record

	---@param extra table?
	local function layout(extra)
		return render.layout(
			record,
			vim.tbl_extend("force", { rows = true, labelled = true, title = false, schema = SCHEMA, editable = true }, extra or {})
		)
	end

	before_each(function()
		helpers.setup({
			buffer = {
				fields = vim.deepcopy(FIELDS),
				editable = {
					{ field = "Status", type = "select" },
					{ field = "PR link", type = "text" },
					{ field = "Description", type = "text" },
				},
			},
		})
		record = helpers.record({
			Title = "T",
			Status = "Todo",
			Priority = "P2",
			Reviewers = { JULIEN, SARAH },
			Changed = "2026-03-05T10:00:00.000Z",
			Description = "Line 1\nLine 2",
		})
	end)

	it("puts a label and its value on one row, labels aligned, with no ## heading", function()
		local lines = layout({ keys = { Status = true, Priority = true, Reviewers = true, ["Last update"] = true } }).lines
		assert.same({
			"Status        Todo ",
			"Priority      P2 ",
			"Reviewers    @Julien @Sarah",
			"Last update  05/03/2026",
		}, lines)
	end)

	it("colours a chip like its status, and a select like its Airtable choice", function()
		local result = layout({ keys = { Status = true, Priority = true } })
		local status = groups_on(result.extmarks, 0)
		assert.is_true(vim.tbl_contains(status, "AirtableLabel"))
		assert.is_true(vim.iter(status):any(function(group)
			return group:match("^AirtableBg") ~= nil
		end))
		local priority = vim.tbl_filter(function(group)
			return group:match("^AirtableBg") ~= nil
		end, groups_on(result.extmarks, 1))
		assert.equals("AirtableBgff6f2c", priority[1]:lower():gsub("^airtablebg", "AirtableBg"))
	end)

	it("lists people for the view to colour, and leaves their text uncoloured", function()
		local result = layout({ keys = { Reviewers = true } })
		assert.equals(2, #result.people)
		assert.same({ "usrJ", 0, 11 }, { result.people[1].id, result.people[1].line, result.people[1].col })
		assert.same({}, vim.tbl_filter(function(group)
			return group == "AirtablePerson"
		end, groups_on(result.extmarks, 0)))
	end)

	it("leaves out an empty read-only field and shows an empty editable one as a dash", function()
		local result = layout({ keys = { Status = true, ["Feature Flag"] = true, Notes = true } })
		assert.same({ "Status         Todo ", "Feature Flag  " }, result.lines)
		assert.equals(1, #result.regions)
		assert.equals(render.DASH, result.regions[1].placeholder)
		assert.same({ 1, 14 }, { result.regions[1].start_row, result.regions[1].start_col })
		record.fields.Status = nil
		result = layout({ keys = { Status = true } })
		assert.same({ "Status  —" }, result.lines)
	end)

	it("has no row at all when every field is empty and read-only", function()
		local result = layout({ keys = { Notes = true, Reviewers = true }, exclude = { Reviewers = true } })
		assert.same({}, result.lines)
	end)

	it("draws a multi-line field as its label, then its body, blank between sections", function()
		record.fields.Notes = "a\nb"
		local result = layout({ keys = { Description = true, Notes = true } })
		assert.same({ "Description", "Line 1", "Line 2", "", "Notes", "a", "b" }, result.lines)
		assert.same({ "Description", "Notes" }, vim.tbl_map(function(s)
			return s.key
		end, result.sections))
		assert.same({ 1, 2, "block" }, { result.regions[1].start_row, result.regions[1].end_row, result.regions[1].kind })
	end)

	it("shows a pane of one plain field as its body only", function()
		local result = layout({ keys = { Description = true }, labelled = false })
		assert.same({ "Line 1", "Line 2" }, result.lines)
	end)

	it("keeps the left bar for an editable row only, and aligns the read-only ones with it", function()
		local result = layout({ keys = { Status = true, Priority = true } })
		local function bar(row)
			for _, mark in ipairs(result.extmarks) do
				if mark.line == row and mark.opts.virt_text_pos == "inline" then
					return mark.opts.virt_text[1]
				end
			end
		end
		assert.equals(render.left_border(), bar(0)[1])
		assert.equals("  ", bar(1)[1])
	end)

	it("draws the rules of the other layouts as wide as any window", function()
		assert.is_true(render.RULE_WIDTH >= 300)
	end)
end)

describe("rows in the view", function()
	local restores, server, columns

	local function open()
		view.open("recROWS")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		return view.session(vim.api.nvim_get_current_buf())
	end

	before_each(function()
		columns = vim.o.columns
		helpers.setup({
			buffer = {
				fields = vim.deepcopy(FIELDS),
				editable = {
					{ field = "PR link", type = "text" },
					{ field = "Title", type = "text" },
					{ field = "Status", type = "select" },
				},
				autosave = { enabled = false },
			},
		})
		local _, restore_notify = helpers.capture_notifications()
		server = helpers.record({ Title = "T", Status = "Todo", Reviewers = { JULIEN, SARAH } }, "recROWS")
		restores = {
			restore_notify,
			helpers.stub(api, {
				get_fields = function(cb)
					cb(SCHEMA, nil)
				end,
				get_record = function(_, cb)
					cb(vim.deepcopy(server), nil)
				end,
				list_record_comments = function(_, cb)
					cb({}, nil)
				end,
				whoami = function(cb)
					cb({ id = "usrS", email = "s@example.com" }, nil)
				end,
			}),
		}
		vim.cmd("silent! only")
		vim.cmd("enew")
	end)

	after_each(function()
		vim.cmd("stopinsert")
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if view.session(buf) and vim.api.nvim_buf_is_valid(buf) then
				pcall(vim.api.nvim_buf_delete, buf, { force = true })
			end
		end
		vim.o.columns = columns
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	it("bolds the viewer among the people of a pane once they are known, wherever the text goes", function()
		local session = open()
		assert.is_true(helpers.wait_for(function()
			return session.viewer ~= nil
		end))
		local pane = panes.of_field(session, "Reviewers")
		local marks = vim.api.nvim_buf_get_extmarks(pane.buf, view.PEOPLE_NS, 0, -1, { details = true })
		local by_group = {}
		for _, mark in ipairs(marks) do
			table.insert(by_group, mark[4].hl_group)
		end
		table.sort(by_group)
		assert.same({ "AirtableMe", "AirtablePerson" }, by_group)
	end)

	it("hides a pane whose fields are all empty and read-only, and shows it back with a value", function()
		local session = open()
		local notes = panes.of_field(session, "Notes")
		assert.is_true(notes.empty)
		local the_view = view._views(session.buf)[1]
		assert.is_nil(the_view.wins[notes.id])
		server.fields.Notes = "now there is text"
		view.refresh(session)
		assert.is_true(helpers.wait_for(function()
			return not notes.empty
		end))
		vim.wait(20)
		view._sync()
		assert.is_not_nil(the_view.wins[notes.id])
	end)

	it("lets i, a and A type into an empty single-line value, which ends its row", function()
		local session = open()
		local buf = panes.enter(session, "PR link")
		local row = vim.tbl_filter(function(r)
			return r.field == "PR link"
		end, session.regions)[1]
		local line = vim.api.nvim_buf_get_lines(buf, row.start_row, row.start_row + 1, false)[1]
		for _, key in ipairs({ "i", "a", "A" }) do
			vim.bo[buf].modifiable = true
			local sr, sc, er, ec = regions.range(buf, row)
			vim.api.nvim_buf_set_text(buf, sr, sc, er, ec, { "" })
			vim.api.nvim_win_set_cursor(0, { row.start_row + 1, #line - 1 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
			vim.api.nvim_feedkeys(vim.keycode(key .. "x<Esc>"), "xt", false)
			assert.equals(line .. "x", vim.api.nvim_buf_get_lines(buf, row.start_row, row.start_row + 1, false)[1], key)
		end
	end)
end)
