local helpers = require("tests.helpers")
local panes = require("tests.panes")
local api = require("airtable.api")
local todo = require("airtable.todo")
local view = require("airtable.view")

describe("todo lists", function()
	it("finds the tasks of a text, indented ones too, and counts the done", function()
		local items = todo.scan({ "- [x] a", "plain", "  * [ ] b", "- [X] c", "-[ ] no", "- [] no" })
		assert.same({ { 0, 0, true }, { 2, 2, false }, { 3, 0, true } }, vim.tbl_map(function(item)
			return { item.row, item.col, item.done }
		end, items))
		assert.equals("2/3", todo.count(items))
		assert.is_nil(todo.count({}))
	end)

	it("conceals the five cells of each task behind ☐ or ☑ and leaves the text alone", function()
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "- [x] done", "- [ ] open" })
		assert.equals("1/2", todo.decorate(buf))
		local marks = vim.api.nvim_buf_get_extmarks(buf, todo.NS, 0, -1, { details = true })
		assert.same({ "☑", "☐" }, vim.tbl_map(function(mark)
			return mark[4].conceal
		end, marks))
		assert.equals(5, marks[1][4].end_col)
		assert.equals("AirtableDone", marks[1][4].hl_group)
		assert.same({ "- [x] done", "- [ ] open" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "nothing" })
		assert.is_nil(todo.decorate(buf))
		assert.same({}, vim.api.nvim_buf_get_extmarks(buf, todo.NS, 0, -1, {}))
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
end)

describe("todo lists in the view", function()
	local restores, server

	local function open()
		view.open("recTODO")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		return view.session(vim.api.nvim_get_current_buf())
	end

	local function title(session, pane)
		return vim.api.nvim_win_get_config(view._views(session.buf)[1].wins[pane.id]).title[1][1]
	end

	before_each(function()
		helpers.setup({
			buffer = { autosave = { enabled = false }, editable = { { field = "Notes", type = "text" } } },
		})
		local _, restore_notify = helpers.capture_notifications()
		server = helpers.record({ Title = "T", Notes = "- [x] one\n- [ ] two\n- [ ] three" }, "recTODO")
		restores = {
			restore_notify,
			panes.stub_comments(api),
			helpers.stub(api, {
				get_fields = function(cb)
					cb(helpers.SCHEMA, nil)
				end,
				get_record = function(_, cb)
					cb(vim.deepcopy(server), nil)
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
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	it("counts the tasks in the pane title, and again when one is ticked", function()
		local session = open()
		local pane = panes.of_field(session, "Notes")
		assert.matches("Notes  1/3", title(session, pane))
		local buf = panes.enter(session, "Notes")
		vim.api.nvim_win_set_cursor(0, { 2, 3 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_text(buf, 1, 3, 1, 4, { "x" })
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
		vim.wait(20)
		view._sync()
		assert.equals("2/3", pane.meta)
		assert.matches("Notes  2/3", title(session, pane))
		assert.is_true(vim.wo[view._views(session.buf)[1].wins[pane.id]].conceallevel == 2)
	end)

	it("shows no count for a pane without tasks", function()
		server.fields.Notes = "just text"
		local session = open()
		local pane = panes.of_field(session, "Notes")
		assert.is_nil(pane.meta)
		assert.is_nil(title(session, pane):find("/", 1, true))
	end)
end)
