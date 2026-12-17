--- The record view's panes in real windows: header, comments, fit, focus, half panes.
local helpers = require("tests.helpers")
local panes = require("tests.panes")
local api = require("airtable.api")
local autosave = require("airtable.autosave")
local view = require("airtable.view")

local ID = "recAAAAAAAAAAAAAA"

local function comment(id, day, author, text, mentioned)
	return {
		id = id,
		text = text,
		createdTime = string.format("2026-03-%02dT12:00:00.000Z", day),
		author = { name = author },
		mentioned = mentioned,
	}
end

describe("record panes", function()
	local restores, server, comments_cb, opened, columns, lines_option

	local function open()
		view.open(ID)
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		return view.session(vim.api.nvim_get_current_buf())
	end

	local function the_view(session)
		return view._views(session.buf)[1]
	end

	local function float(session, id)
		local win = the_view(session).wins[id]
		return win and vim.api.nvim_win_is_valid(win) and win or nil
	end

	local function settle()
		vim.wait(20)
		view._sync()
	end

	before_each(function()
		columns, lines_option = vim.o.columns, vim.o.lines
		vim.o.lines = 40
		helpers.setup()
		local _, restore_notify = helpers.capture_notifications()
		opened = {}
		comments_cb = nil
		server = helpers.record({
			Title = "Fix login",
			Status = "Todo",
			Description = "Line 1\nLine 2",
			Estimate = 3,
			Updated = "2026-01-01T00:00:00.000Z",
		}, ID)
		local schema = vim.deepcopy(helpers.SCHEMA)
		schema.Updated = { type = "lastModifiedTime" }
		restores = {
			restore_notify,
			helpers.stub(api, {
				get_fields = function(cb)
					cb(schema, nil)
				end,
				get_record = function(_, cb)
					cb(vim.deepcopy(server), nil)
				end,
				list_record_comments = function(_, cb)
					comments_cb = cb
				end,
				whoami = function(cb)
					cb({ id = "usrME", email = "me@example.com" }, nil)
				end,
				record_url = function(id, cb)
					cb("https://airtable.com/appTEST/tblTEST/" .. id, nil)
				end,
				update_record = function(_, fields, cb)
					server.fields = vim.tbl_extend("force", server.fields, fields)
					if cb then
						vim.schedule(function()
							cb(vim.deepcopy(server), nil)
						end)
						return
					end
					return vim.deepcopy(server), nil
				end,
			}),
			helpers.stub(vim.ui, {
				open = function(url)
					table.insert(opened, url)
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
		vim.cmd("silent! only")
		vim.o.columns, vim.o.lines = columns, lines_option
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	describe("header", function()
		it("is borderless on top: the title, a row of cues and a rule, the save state and when it was updated", function()
			local session = open()
			local win = float(session, "header")
			local cfg = vim.api.nvim_win_get_config(win)
			assert.same({ 0, 0, 3 }, { cfg.row, cfg.col, cfg.height })
			assert.equals(vim.api.nvim_win_get_width(the_view(session).host_win), cfg.width)
			local buf = view.pane(session, "header").buf
			assert.same({ "# Fix login", "", "" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
			local right = vim.api.nvim_buf_get_extmarks(buf, view.NAMESPACE, 0, -1, { details = true })
			local texts = vim.tbl_map(function(mark)
				return mark[4].virt_text and mark[4].virt_text[1][1] or ""
			end, right)
			assert.is_truthy(vim.iter(texts):find(function(t)
				return t:match("^updated ")
			end))

			panes.enter(session, "header")
			vim.api.nvim_win_set_cursor(0, { 1, 4 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
			vim.api.nvim_buf_set_text(buf, 0, 11, 0, 11, { "!" })
			vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
			local status = vim.api.nvim_buf_get_extmarks(buf, autosave.STATUS_NS, 0, -1, { details = true })
			assert.equals("  ● unsaved", status[1][4].virt_text[1][1])
		end)
	end)

	describe("comments pane", function()
		it("shows a loading line at once, then the comments, newest and mentions first", function()
			local session = open()
			local buf = view.pane(session, "comments").buf
			assert.is_not_nil(float(session, "comments"))
			assert.same({ view.LOADING_COMMENTS }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
			comments_cb({
				comment("c1", 3, "Ann", "oldest"),
				comment("c2", 20, "Bob", "newest"),
				comment("c3", 10, "Cy", "hey @[usrME]", { usrME = { id = "usrME", displayName = "Me" } }),
			}, nil)
			settle()
			local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
			local cy, bob, ann = text:find("Cy", 1, true), text:find("Bob", 1, true), text:find("Ann", 1, true)
			assert.is_true(cy < bob and bob < ann)
			assert.is_truthy(text:find("20/03", 1, true))
			assert.is_false(vim.bo[buf].modifiable)
		end)

		it("goes away when the record has none", function()
			local session = open()
			comments_cb({}, nil)
			settle()
			assert.is_nil(float(session, "comments"))
		end)

		it("opens the record menu on <CR>, and Open in browser is in it", function()
			local session = open()
			comments_cb({ comment("c1", 3, "Ann", "hello") }, nil)
			settle()
			panes.enter(session, "comments")
			local menus = {}
			local restore = helpers.stub(require("honcho"), {
				menu = function(title, items)
					table.insert(menus, items)
				end,
			})
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			restore()
			assert.equals(1, #menus)
			local labels = vim.tbl_map(function(item)
				return item.label
			end, menus[1])
			assert.is_true(vim.tbl_contains(labels, "Open in browser"))
			assert.is_true(vim.tbl_contains(labels, "Show comment"))
			assert.same({}, opened)
		end)

		it("folds the comments after the third, counts them in its title and tells the last one when folded", function()
			local session = open()
			comments_cb({
				comment("c1", 1, "Ann", "one"),
				comment("c2", 2, "Bob", "two"),
				comment("c3", 3, "Cy", "three"),
				comment("c4", 4, "Di", "four"),
				comment("c5", 5, "Ed", "hey @[usrME]", { usrME = { id = "usrME", displayName = "Me" } }),
			}, nil)
			settle()
			local title = vim.api.nvim_win_get_config(float(session, "comments")).title[1][1]
			assert.matches("Comments  5 · @ 1", title)
			local pane = view.pane(session, "comments")
			local lines = vim.api.nvim_buf_get_lines(pane.buf, 0, -1, false)
			assert.equals("@Ed · 05/03  @", lines[1])
			assert.is_truthy(vim.iter(lines):find("@Ann · 01/03  one"))
			session.folded.comments = true
			view._sync()
			title = vim.api.nvim_win_get_config(float(session, "comments")).title[1][1]
			assert.matches("▸ Comments  5 · @ 1  last @Ed ", title)
		end)
	end)

	describe("fit", function()
		it("sizes the panes to their text and leaves no page to scroll", function()
			local session = open()
			comments_cb({}, nil)
			settle()
			local v = the_view(session)
			local cfg = vim.api.nvim_win_get_config(float(session, "editable_text"))
			assert.equals(2, cfg.height)
			assert.same({ "win", v.host_win, 20 }, { cfg.relative, cfg.win, cfg.zindex })
			local host_height = vim.api.nvim_win_get_height(v.host_win)
			for _, rect in ipairs(v.rects) do
				assert.is_true(rect.row + rect.height <= host_height, rect.id)
			end
		end)

		it("opens the focused pane in full and ends the others with +N lines", function()
			local long = {}
			for i = 1, 40 do
				long[i] = "line " .. i
			end
			server.fields.Description = table.concat(long, "\n")
			server.fields.Notes = table.concat(vim.list_slice(long, 1, 10), "\n")
			local session = open()
			comments_cb({}, nil)
			panes.enter(session, "Notes")
			settle()
			local notes = vim.api.nvim_win_get_config(float(session, "read_only_text"))
			local description = vim.api.nvim_win_get_config(float(session, "editable_text"))
			assert.equals(10, notes.height)
			assert.is_true(description.height < 40)
			assert.equals(string.format(" +%d lines ", 40 - description.height), description.footer[1][1])

			panes.enter(session, "Description")
			settle()
			local grown = vim.api.nvim_win_get_config(float(session, "editable_text"))
			assert.is_true(grown.height > description.height)
			--- Taller than the window: it takes it all, and the other panes wait for <C-j>/<C-k>.
			assert.equals(vim.api.nvim_win_get_height(the_view(session).host_win) - 5, grown.height)
			assert.is_nil(float(session, "read_only_text"))
			vim.api.nvim_feedkeys(vim.keycode("<C-j>"), "x", false)
			assert.equals("read_only_text", view.pane_of(vim.api.nvim_get_current_buf()).id)
			assert.equals(10, vim.api.nvim_win_get_config(float(session, "read_only_text")).height)
		end)
	end)

	describe("columns", function()
		local function cols(session)
			local found = {}
			for _, id in ipairs({ "pane1", "pane2", "pane3" }) do
				found[id] = vim.api.nvim_win_get_config(float(session, id)).col
			end
			return found
		end

		before_each(function()
			helpers.setup({
				buffer = {
					layout = {
						{ title = "Ticket", fields = { "Status" } },
						{ title = "Size", fields = { "Estimate" } },
						{ title = "Text", fields = { "Description", "PR link", "Notes" } },
					},
				},
			})
		end)

		it("flow the panes in order: three wide, two mid, one stacked under buffer.stack_below", function()
			vim.o.columns = 200
			local session = open()
			comments_cb({}, nil)
			settle()
			local wide = cols(session)
			assert.is_true(wide.pane1 < wide.pane2 and wide.pane2 < wide.pane3)

			vim.o.columns = 140
			settle()
			local mid = cols(session)
			assert.equals(mid.pane1, 0)
			assert.is_true(mid.pane3 > 0)
			assert.equals(2, #vim.tbl_keys(vim.iter(vim.tbl_values(mid)):fold({}, function(acc, col)
				acc[col] = true
				return acc
			end)))

			vim.o.columns = 80
			settle()
			local narrow = cols(session)
			assert.same({ 0, 0, 0 }, { narrow.pane1, narrow.pane2, narrow.pane3 })
		end)

		it("move the cursor with <C-l> and <C-h> to the pane beside, <C-j> and <C-k> along the column", function()
			vim.o.columns = 140
			local session = open()
			comments_cb({}, nil)
			settle()
			panes.enter(session, "pane1")
			local function current()
				return view.pane_of(vim.api.nvim_get_current_buf()).id
			end
			vim.api.nvim_feedkeys(vim.keycode("<C-j>"), "x", false)
			assert.equals("pane2", current())
			vim.api.nvim_feedkeys(vim.keycode("<C-l>"), "x", false)
			assert.equals("pane3", current())
			vim.api.nvim_feedkeys(vim.keycode("<C-h>"), "x", false)
			assert.is_truthy(current():match("^pane[12]$"))
		end)
	end)

	describe("levels", function()
		local function current_win_state()
			return {
				win = vim.api.nvim_get_current_win(),
				buf = vim.api.nvim_get_current_buf(),
				cursor = vim.api.nvim_win_get_cursor(0),
				mode = vim.api.nvim_get_mode().mode,
			}
		end

		local function visible(session)
			local ids = {}
			for id, win in pairs(the_view(session).wins) do
				if id ~= "header" and vim.api.nvim_win_is_valid(win) then
					table.insert(ids, id)
				end
			end
			table.sort(ids)
			return ids
		end

		it("= shows the pane alone, - shows the others again, then folds it, = opens it", function()
			local session = open()
			comments_cb({}, nil)
			panes.enter(session, "Description")
			settle()
			local before = current_win_state()
			assert.same({ "editable", "editable_text" }, visible(session))

			vim.api.nvim_feedkeys("=", "x", false)
			assert.same({ "editable_text" }, visible(session))
			assert.same(before, current_win_state())
			local cfg = vim.api.nvim_win_get_config(float(session, "editable_text"))
			assert.equals(vim.api.nvim_win_get_width(the_view(session).host_win), cfg.width + 2)

			vim.api.nvim_feedkeys("-", "x", false)
			assert.same({ "editable", "editable_text" }, visible(session))
			assert.same(before, current_win_state())

			vim.api.nvim_feedkeys("-", "x", false)
			assert.is_true(session.folded.editable_text)
			assert.equals(1, vim.api.nvim_win_get_config(float(session, "editable_text")).height)
			assert.same(before.win, vim.api.nvim_get_current_win())

			vim.api.nvim_feedkeys("=", "x", false)
			assert.is_nil(session.folded.editable_text)
			assert.is_nil(session.zoomed)
		end)

		it("counts the panes left out in the header, and moving to another pane shows them again", function()
			local session = open()
			comments_cb({}, nil)
			panes.enter(session, "Description")
			settle()
			local function header_right()
				local buf = view.pane(session, "header").buf
				for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, view.NAMESPACE, 0, -1, { details = true })) do
					if mark[4].virt_text_pos == "right_align" then
						return mark[4].virt_text[1][1]
					end
				end
			end
			assert.matches("^updated", header_right())
			vim.api.nvim_feedkeys("=", "x", false)
			assert.matches("^%+1 hidden · updated", header_right())
			vim.api.nvim_feedkeys(vim.keycode("<C-k>"), "x", false)
			assert.is_nil(session.zoomed)
			assert.matches("^updated", header_right())
		end)

		it("is bindable: raise and lower are menu actions of the keys option", function()
			helpers.setup({ keys = { raise = "gz", lower = "gx" } })
			local session = open()
			comments_cb({}, nil)
			panes.enter(session, "Description")
			vim.api.nvim_feedkeys("gz", "x", false)
			assert.equals("editable_text", session.zoomed)
			vim.api.nvim_feedkeys("gx", "x", false)
			assert.is_nil(session.zoomed)
		end)
	end)

	describe("borders", function()
		it("are faint, the one of the pane with the cursor coloured; leaving the view fades it", function()
			local session = open()
			comments_cb({}, nil)
			panes.enter(session, "Description")
			settle()
			local function hl(id)
				return vim.wo[float(session, id)].winhighlight
			end
			assert.matches("FloatBorder:AirtableBorderActive", hl("editable_text"))
			assert.matches("FloatBorder:AirtableBorder$", hl("editable"))
			panes.enter(session, "editable")
			settle()
			assert.matches("FloatBorder:AirtableBorderActive", hl("editable"))
			assert.matches("FloatBorder:AirtableBorder$", hl("editable_text"))
			vim.cmd("vsplit")
			vim.cmd("enew")
			settle()
			assert.matches("FloatBorder:AirtableBorder$", hl("editable"))
		end)
	end)

	it("closes the panes and stops nothing running when the record goes", function()
		local session = open()
		local wins = vim.tbl_values(the_view(session).wins)
		vim.api.nvim_buf_delete(session.buf, { force = true })
		for _, win in ipairs(wins) do
			assert.is_false(vim.api.nvim_win_is_valid(win))
		end
		assert.is_nil(session.timer)
		assert.is_nil(view.session(session.buf))
	end)
end)
