-- Drives the record panes with real keystrokes (feedkeys), to cover the insert-mode
-- gating and guard mappings the API-level tests can't reach.
local helpers = require("tests.helpers")
local panes = require("tests.panes")
local api = require("airtable.api")
local view = require("airtable.view")
local regions = require("airtable.regions")

-- feedkeys "x" runs the keys without returning to the main loop, so TextChanged never
-- fires on its own: fire it like the loop would once typing stops.
local function keys(str)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(str, true, false, true), "xt", false)
	vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
end

describe("record buffer keystrokes", function()
	local session, calls, restore_api, restore_comments, notified, restore_notify, server_fields

	local function warnings()
		return vim.tbl_filter(function(n)
			return n.level >= vim.log.levels.WARN
		end, notified)
	end
	local function lines()
		return vim.api.nvim_buf_get_lines(0, 0, -1, false)
	end
	local function text(field)
		for _, r in ipairs(session.regions) do
			if r.field == field then
				return regions.text(r.buf, r)
			end
		end
	end
	local function cursor(row, col)
		vim.api.nvim_win_set_cursor(0, { row + 1, col })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
	end
	local function open()
		view.open("recTEST1")
		helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end)
		session = view.session(vim.api.nvim_get_current_buf())
	end

	before_each(function()
		helpers.setup()
		notified, restore_notify = helpers.capture_notifications()
		calls = {}
		server_fields = { Title = "Fix login", Description = "Line 1\nLine 2", Estimate = 3 }
		local server = helpers.record(server_fields)
		restore_comments = panes.stub_comments(api)
		restore_api = helpers.stub(api, {
			get_fields = function(cb)
				cb(helpers.SCHEMA, nil)
			end,
			get_record = function(_, cb)
				cb(vim.deepcopy(server), nil)
			end,
			update_record = function(_, fields, callback)
				table.insert(calls, fields)
				server.fields = vim.tbl_extend("force", server.fields, fields)
				if callback then
					vim.schedule(function()
						callback(vim.deepcopy(server), nil)
					end)
					return
				end
				return vim.deepcopy(server), nil
			end,
		})
		vim.cmd("silent! only")
		open()
	end)

	after_each(function()
		vim.cmd("stopinsert")
		if vim.api.nvim_buf_is_valid(session.buf) then
			vim.api.nvim_buf_delete(session.buf, { force = true })
		end
		restore_api()
		restore_comments()
		restore_notify()
	end)

	it("types into a field in insert mode and autosaves it", function()
		panes.enter(session, "Description")
		cursor(0, 0)
		keys("A more<Esc>")
		assert.are.equal("Line 1 more\nLine 2", text("Description"))
		assert.is_true(helpers.wait_for(function()
			return #calls == 1
		end))
		assert.are.same({ Description = "Line 1 more\nLine 2" }, calls[1])
	end)

	it("adds lines to a multi-line field with o and <CR>", function()
		panes.enter(session, "Description")
		cursor(1, 0)
		keys("oLine 3<CR>Line 4<Esc>")
		assert.are.equal("Line 1\nLine 2\nLine 3\nLine 4", text("Description"))
		assert.same({ "Line 1", "Line 2", "Line 3", "Line 4" }, lines())
	end)

	it("refuses typing on read-only lines", function()
		panes.enter(session, "editable")
		cursor(0, 0) -- the Status row: a select, edited from its picker
		pcall(keys, "ixyz<Esc>")
		assert.are.equal("Status    —", lines()[1])
		cursor(2, 3) -- the label of the Estimate row
		pcall(keys, "ixyz<Esc>")
		assert.are.equal("Estimate  3", lines()[3])
	end)

	it("blocks <BS> at a field's start instead of joining it with its label", function()
		panes.enter(session, "editable")
		assert.are.equal("Estimate  3", lines()[3])
		cursor(2, 10)
		keys("i<BS><BS><Esc>")
		assert.are.equal("Estimate  3", lines()[3])
		assert.are.equal("3", text("Estimate"))
	end)

	it("keeps single-line fields single-line (o, <CR>)", function()
		panes.enter(session, "header")
		cursor(0, 5)
		keys("o")
		keys("A<CR>!<Esc>")
		assert.same({ "# Fix login!", "" }, lines())
	end)

	it("supports change operators inside a field", function()
		panes.enter(session, "header")
		cursor(0, 2)
		keys("ciwRepair<Esc>")
		assert.are.equal("Repair login", text("Title"))
	end)

	it("undo of an edit is itself saved", function()
		local header = panes.enter(session, "header")
		cursor(0, 2)
		keys("ciwRepair<Esc>")
		vim.cmd("write")
		keys("u")
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = header })
		assert.are.equal("Fix login", text("Title"))
		vim.cmd("write")
		helpers.wait_for(function()
			return #calls == 2
		end)
		assert.are.same({ Title = "Fix login" }, calls[#calls])
	end)

	describe("with a value ending in a line break", function()
		before_each(function()
			vim.api.nvim_buf_delete(session.buf, { force = true })
			server_fields.Description = "Line 1\n"
			open()
			panes.enter(session, "Description")
		end)

		it("edits it without a read-only violation and keeps the trailing break", function()
			cursor(0, 0)
			keys("A more<Esc>")
			vim.wait(30)
			assert.are.same({}, warnings())
			assert.are.equal("Line 1 more\n", text("Description"))
		end)

		it("still deletes its empty last line cleanly with dd", function()
			cursor(1, 0)
			keys("dd")
			vim.wait(30)
			assert.are.same({}, warnings())
			assert.are.equal("Line 1", text("Description"))
			assert.same({ "Line 1" }, lines())
		end)
	end)

	it("opens the URL under the cursor with go", function()
		local opened
		local restore = helpers.stub(vim.ui, {
			open = function(url)
				opened = url
			end,
		})
		panes.enter(session, "editable")
		cursor(1, 9) -- the empty PR link value: a normal-mode cursor stops before its end
		keys("ihttps://x.y/1<Esc>")
		cursor(1, 14)
		keys("go")
		restore()
		assert.are.equal("https://x.y/1", opened)
	end)

	it("keeps 'e' as the end-of-word motion outside select fields", function()
		panes.enter(session, "Description")
		cursor(0, 0)
		keys("e")
		assert.are.same({ 1, 3 }, vim.api.nvim_win_get_cursor(0))
	end)

	it("pastes lines below a field's last line into the field (yyp)", function()
		panes.enter(session, "Description")
		cursor(1, 0)
		keys("yyp")
		assert.are.equal("Line 1\nLine 2\nLine 2", text("Description"))
		assert.same({ "Line 1", "Line 2", "Line 2" }, lines())
	end)

	it("opens a line above a field's first line into the field (O)", function()
		panes.enter(session, "Description")
		cursor(0, 0)
		keys("OLine 0<Esc>")
		assert.are.equal("Line 0\nLine 1\nLine 2", text("Description"))
		assert.are.equal("Line 0", lines()[1])
	end)

	it("puts the cursor at a field's end and makes it editable from focus_field", function()
		view.focus_field(session, "Estimate")
		vim.wait(20)
		vim.cmd("stopinsert")
		local pane = view.pane(session, "editable")
		assert.equals(pane.buf, vim.api.nvim_get_current_buf())
		assert.are.same({ 3, 11 }, vim.api.nvim_win_get_cursor(0))
		assert.is_true(vim.bo[pane.buf].modifiable)
	end)
end)
