local helpers = require("tests.helpers")
local headers = require("airtable.header")

local SCHEMA = vim.deepcopy(helpers.SCHEMA)
SCHEMA.Priority = {
	type = "singleSelect",
	choices = { { name = "P2", color = "orangeBright" } },
}
SCHEMA.Assignee = { type = "singleCollaborator" }
SCHEMA.LOE = { type = "number" }

local FIELDS = {
	{ key = "title", field = "Title" },
	{ key = "Status", field = "Status" },
	{ key = "Priority", field = "Priority" },
	{ key = "QA Assignee", field = "Assignee" },
	{ key = "Feature Flag", field = "PR link" },
	{ key = "Description", field = "Description" },
}

local ME = { id = "usrME", email = "me@example.com", name = "Maxime" }

---@param row { [1]: string }[]
---@return string
local function text(row)
	return table.concat(vim.tbl_map(function(chunk)
		return chunk[1]
	end, row), "")
end

---@param layout AirtableLayout
---@return { [1]: string }[][] the virtual text rows, in order
local function cue_rows(layout)
	local rows = {}
	for _, mark in ipairs(layout.extmarks) do
		if mark.opts.virt_text and mark.line >= 1 then
			table.insert(rows, mark.opts.virt_text)
		end
	end
	return rows
end

describe("header", function()
	local record

	before_each(function()
		helpers.setup({ buffer = { fields = vim.deepcopy(FIELDS) } })
		record = helpers.record({
			Title = "Fix login",
			Status = "Todo",
			Priority = "P2",
			Assignee = ME,
			["PR link"] = "ff-example",
			LOE = 3,
		})
	end)

	it("is the title, the cues found by the words of the keys, then a rule", function()
		local layout, rows = headers.layout(record, { schema = SCHEMA, editable = true, width = 120 })
		assert.equals(1, rows)
		assert.same({ "# Fix login", "", "" }, layout.lines)
		local cues = cue_rows(layout)
		assert.equals(2, #cues)
		assert.matches("Todo", text(cues[1]))
		assert.matches("P2", text(cues[1]))
		assert.matches("@Maxime", text(cues[1]))
		assert.is_truthy(text(cues[2]):find("─", 1, true))
		assert.equals("AirtableRule", cues[2][1][2])
		assert.is_true(layout.has_people)
	end)

	it("takes the chip and the cues from buffer.header, even for a field the buffer does not show", function()
		helpers.setup({
			buffer = { fields = vim.deepcopy(FIELDS), header = { chip = "Priority", cues = { "LOE (Jours)", "LOE" } } },
		})
		record.fields["LOE (Jours)"] = "4"
		local layout = headers.layout(record, { schema = SCHEMA, width = 120 })
		local first = text(cue_rows(layout)[1])
		assert.matches("P2", first)
		assert.matches("LOE 4", first)
		assert.matches("LOE 3", first)
		assert.is_nil(first:find("Todo", 1, true))
	end)

	it("draws no cue for an empty value, and no row when there is none", function()
		record.fields = { Title = "T" }
		local layout, rows = headers.layout(record, { schema = SCHEMA, width = 120 })
		assert.equals(0, rows)
		assert.same({ "# T", "" }, layout.lines)
	end)

	it("puts the viewer in bold and the others in the person colour", function()
		local layout = headers.layout(record, { schema = SCHEMA, width = 120, viewer = { id = "usrME" } })
		local groups = vim.tbl_map(function(chunk)
			return chunk[2]
		end, cue_rows(layout)[1])
		assert.is_true(vim.tbl_contains(groups, "AirtableMe"))
		layout = headers.layout(record, { schema = SCHEMA, width = 120, viewer = { id = "usrOTHER" } })
		groups = vim.tbl_map(function(chunk)
			return chunk[2]
		end, cue_rows(layout)[1])
		assert.is_true(vim.tbl_contains(groups, "AirtablePerson"))
	end)

	it("moves what does not fit to a second row, and drops what fits in neither", function()
		local _, wide = headers.layout(record, { schema = SCHEMA, width = 120 })
		local layout, narrow = headers.layout(record, { schema = SCHEMA, width = 30 })
		assert.equals(1, wide)
		assert.equals(2, narrow)
		assert.equals(4, #layout.lines)
		local _, tiny = headers.layout(record, { schema = SCHEMA, width = 4 })
		assert.is_true(tiny <= headers.MAX_CUE_ROWS)
	end)

	it("keeps the title editable at the same place", function()
		local layout = headers.layout(record, { schema = SCHEMA, editable = true, width = 120 })
		assert.equals(1, #layout.regions)
		assert.same({ "Title", 0, 2 }, { layout.regions[1].field, layout.regions[1].start_row, layout.regions[1].start_col })
	end)
end)

describe("header in the view", function()
	local view = require("airtable.view")
	local panes = require("tests.panes")
	local api = require("airtable.api")
	local restores, columns, whoami_calls

	before_each(function()
		columns = vim.o.columns
		helpers.setup({ buffer = { fields = vim.deepcopy(FIELDS) } })
		local _, restore_notify = helpers.capture_notifications()
		whoami_calls = 0
		local server = helpers.record({ Title = "Fix login", Status = "Todo", Priority = "P2", Assignee = ME }, "recHEAD")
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
					whoami_calls = whoami_calls + 1
					cb({ id = "usrME", email = "me@example.com" }, nil)
				end,
			}),
		}
		vim.cmd("silent! only")
		vim.cmd("enew")
	end)

	after_each(function()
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

	it("asks who the viewer is when a cue names someone, and draws them in bold", function()
		view.open("recHEAD")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		local session = view.session(vim.api.nvim_get_current_buf())
		assert.is_true(helpers.wait_for(function()
			return session.viewer ~= nil
		end))
		assert.equals(1, whoami_calls)
		local buf = view.pane(session, "header").buf
		local marks = vim.api.nvim_buf_get_extmarks(buf, view.NAMESPACE, 0, -1, { details = true })
		local bold = vim.iter(marks):any(function(mark)
			return vim.iter(mark[4].virt_text or {}):any(function(chunk)
				return chunk[2] == "AirtableMe"
			end)
		end)
		assert.is_true(bold)
	end)

	it("draws the cues again for the new width", function()
		vim.o.columns = 120
		view.open("recHEAD")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		local session = view.session(vim.api.nvim_get_current_buf())
		local pane = view.pane(session, "header")
		assert.equals(3, pane.line_count)
		vim.o.columns = 22
		vim.wait(20)
		view._sync()
		assert.equals(4, pane.line_count)
		assert.equals(vim.api.nvim_win_get_width(view._views(session.buf)[1].host_win), pane.width)
		panes.enter(session, "header")
	end)
end)
