local helpers = require("tests.helpers")
local panes = require("tests.panes")
local api = require("airtable.api")
local view = require("airtable.view")
local regions = require("airtable.regions")

local RECORD_FIELDS = { Title = "Fix login", Status = "Todo", Description = "Line 1\nLine 2", Estimate = 3 }

describe("record buffer", function()
	local calls, restore_api, restore_comments, notified, restore_notify, server

	local function open()
		view.open("recTEST1")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		return view.session(vim.api.nvim_get_current_buf())
	end

	local function region(session, field)
		for _, r in ipairs(session.regions) do
			if r.field == field then
				return r
			end
		end
	end

	local function changed(buf)
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
	end

	local function cursor(row, col)
		vim.api.nvim_win_set_cursor(0, { row + 1, col })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
	end

	local function lines(buf)
		return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	end

	before_each(function()
		helpers.setup()
		notified, restore_notify = helpers.capture_notifications()
		calls = {}
		server = helpers.record(vim.deepcopy(RECORD_FIELDS))
		restore_comments = panes.stub_comments(api)
		restore_api = helpers.stub(api, {
			get_fields = function(cb)
				cb(helpers.SCHEMA, nil)
			end,
			get_record = function(_, cb)
				cb(vim.deepcopy(server), nil)
			end,
			update_record = function(record_id, fields, callback)
				table.insert(calls, { fields = fields, sync = callback == nil })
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
	end)

	after_each(function()
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if view.session(buf) and vim.api.nvim_buf_is_valid(buf) then
				vim.api.nvim_buf_delete(buf, { force = true })
			end
		end
		restore_api()
		restore_comments()
		restore_notify()
	end)

	it("resume shows a loading toast at once, before the record arrives", function()
		local pending
		local restore = helpers.stub(api, {
			get_record = function(_, cb)
				pending = cb
			end,
		})
		local restore_view = helpers.stub(view, {
			last_record_id = function()
				return "recLAST"
			end,
		})
		require("airtable").resume()
		restore_view()
		restore()
		assert.is_not_nil(pending)
		assert.is_nil(view.session(vim.api.nvim_get_current_buf()))
		assert.equals("Airtable · Loading", notified[#notified].title)
		assert.equals("fetching the record…", notified[#notified].message)
	end)

	it("opens an acwrite record buffer, the panes markdown-highlighted", function()
		local session = open()
		local buf = session.buf
		assert.are.equal("acwrite", vim.bo[buf].buftype)
		assert.are.equal("airtable", vim.bo[buf].filetype)
		local header = view.pane(session, "header").buf
		assert.are.equal("acwrite", vim.bo[header].buftype)
		assert.is_not_nil(vim.treesitter.highlighter.active[header])
		assert.are.equal("markdown", vim.treesitter.get_parser(header):lang())
		assert.same({ "# Fix login", "", "" }, lines(header))
		assert.is_false(vim.bo[buf].modified)
		assert.matches("airtable://Fix login$", vim.api.nvim_buf_get_name(buf))
	end)

	it("doesn't trigger markdown filetype tooling", function()
		local attached = false
		local group = vim.api.nvim_create_augroup("airtable_test_md", { clear = true })
		vim.api.nvim_create_autocmd("FileType", {
			group = group,
			pattern = "markdown",
			callback = function()
				attached = true
			end,
		})
		local session = open()
		vim.api.nvim_del_augroup_by_id(group)
		assert.is_false(attached)
		assert.is_true(vim.b[session.buf].disable_autoformat)
		for _, pane in ipairs(session.panes) do
			assert.are_not.equal("markdown", vim.bo[pane.buf].filetype)
		end
	end)

	it("is only modifiable while the cursor is inside an editable field", function()
		local session = open()
		local buf = panes.enter(session, "editable")
		assert.equals("Estimate  3", lines(buf)[3])
		cursor(2, 0) -- its label
		assert.is_false(vim.bo[buf].modifiable)
		cursor(2, 10) -- the value of Estimate
		assert.is_true(vim.bo[buf].modifiable)
		local header = panes.enter(session, "header")
		cursor(0, 0) -- "#" of the title
		assert.is_false(vim.bo[header].modifiable)
		cursor(0, 4) -- title text
		assert.is_true(vim.bo[header].modifiable)
	end)

	it("autosaves edits typed into a pane after the debounce", function()
		local session = open()
		local buf = panes.enter(session, "Description")
		assert.same({ "Line 1", "Line 2" }, lines(buf))
		cursor(1, 6)
		vim.api.nvim_buf_set_text(buf, 1, 6, 1, 6, { "", "Line 3" })
		changed(buf)
		assert.is_true(vim.bo[session.buf].modified)
		assert.is_true(vim.bo[buf].modified)

		assert.is_true(helpers.wait_for(function()
			return #calls == 1 and not vim.bo[session.buf].modified
		end))
		assert.are.same({ Description = "Line 1\nLine 2\nLine 3" }, calls[1].fields)
		assert.is_false(vim.bo[buf].modified)
	end)

	it("reverts edits to read-only text but keeps field edits", function()
		local session = open()
		local header = panes.enter(session, "header")
		cursor(0, 10)
		vim.api.nvim_buf_set_text(header, 0, 11, 0, 11, { "!" })
		changed(header)
		local buf = panes.enter(session, "editable")
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "## Hacked" })
		changed(buf)

		assert.is_true(helpers.wait_for(function()
			return lines(buf)[1] == "Status     Todo "
		end))
		assert.are.equal("# Fix login!", lines(header)[1])
		assert.is_true(vim.iter(notified):any(function(n)
			return n.message:find("change reverted", 1, true) ~= nil
		end))
		assert.is_true(helpers.wait_for(function()
			return #calls == 1
		end))
		assert.are.same({ Title = "Fix login!" }, calls[1].fields)
	end)

	it("restores structure when a single-line field gets a line break (paste)", function()
		local session = open()
		local header = panes.enter(session, "header")
		cursor(0, 10)
		vim.api.nvim_buf_set_text(header, 0, 11, 0, 11, { "", "pasted" })
		changed(header)
		assert.is_true(helpers.wait_for(function()
			return lines(header)[1] == "# Fix login pasted"
		end))
		assert.equals(3, #lines(header))
	end)

	it("handles `dd` on a field's last line without touching the layout", function()
		local session = open()
		local buf = panes.enter(session, "Description")
		cursor(1, 0)
		vim.cmd("normal! dd")
		changed(buf)
		assert.are.equal("Line 1", regions.text(buf, region(session, "Description")))
		assert.same({ "Line 1" }, lines(buf))
		local editable = view.pane(session, "editable").buf
		assert.are.equal("Estimate  3", lines(editable)[3])
	end)

	it("saves right away on :w, in the background", function()
		local session = open()
		local header = panes.enter(session, "header")
		cursor(0, 2)
		vim.api.nvim_buf_set_text(header, 0, 2, 0, 11, { "Renamed" })
		changed(header)
		vim.cmd("write")
		assert.are.equal(1, #calls)
		assert.is_false(calls[1].sync)
		-- The stub answers on the next tick: :w returned before Airtable did.
		assert.are.equal("saving", session.status)
		assert.is_false(vim.bo[session.buf].modified)
		assert.is_true(helpers.wait_for(function()
			return session.status == "saved"
		end))
		assert.matches("airtable://Renamed$", vim.api.nvim_buf_get_name(session.buf))
	end)

	it("shows edits made during a save as unsaved until :w queues them", function()
		local session = open()
		local header = panes.enter(session, "header")
		cursor(0, 2)
		vim.api.nvim_buf_set_text(header, 0, 2, 0, 11, { "One" })
		changed(header)
		vim.cmd("write")
		vim.api.nvim_buf_set_text(header, 0, 2, 0, 5, { "Two" })
		changed(header)
		assert.is_true(vim.bo[session.buf].modified)
		vim.cmd("write")
		assert.is_false(vim.bo[session.buf].modified)
		assert.is_true(helpers.wait_for(function()
			return #calls == 2
		end))
		assert.are.same({ Title = "Two" }, calls[2].fields)
	end)

	it("waits for the save in flight when the buffer goes away, without sending it twice", function()
		local session = open()
		local header = panes.enter(session, "header")
		cursor(0, 2)
		vim.api.nvim_buf_set_text(header, 0, 2, 0, 11, { "Last" })
		changed(header)
		vim.cmd("write")
		vim.api.nvim_buf_delete(session.buf, { force = true })
		assert.are.equal(1, #calls)
		assert.are.same({ Title = "Last" }, calls[1].fields)
	end)

	it("saves pending edits when the buffer is wiped", function()
		local session = open()
		local header = panes.enter(session, "header")
		cursor(0, 2)
		vim.api.nvim_buf_set_text(header, 0, 2, 0, 11, { "Bye" })
		changed(header)
		vim.api.nvim_buf_delete(session.buf, { force = true })
		assert.are.equal(1, #calls)
		assert.are.same({ Title = "Bye" }, calls[1].fields)
		assert.is_false(vim.api.nvim_buf_is_valid(header))
	end)

	it("reuses the record's buffer when reopened, keeping unsaved edits", function()
		helpers.setup({ buffer = { autosave = { enabled = false } } })
		local session = open()
		local buf = panes.enter(session, "Description")
		cursor(0, 0)
		vim.api.nvim_buf_set_text(buf, 0, 0, 0, 6, { "Unsaved" })
		changed(buf)
		server.fields.Estimate = 8

		local again = open()
		assert.are.equal(session.buf, again.buf)
		local description = region(again, "Description")
		assert.are.equal("Unsaved\nLine 2", regions.text(description.buf, description))
		local estimate = region(again, "Estimate")
		assert.are.equal("8", regions.text(estimate.buf, estimate))
		assert.is_true(vim.bo[again.buf].modified)
	end)

	it("doesn't let undo go back past the initial render", function()
		local session = open()
		local header = panes.enter(session, "header")
		vim.cmd("silent! undo")
		assert.are.equal("# Fix login", lines(header)[1])
	end)
end)
