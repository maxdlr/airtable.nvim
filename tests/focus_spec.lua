--- Every menu and float gives the focus back exactly: window, cursor and mode. Insert
--- mode is faked (see helpers.fake_mode): a headless script never enters it.
local helpers = require("tests.helpers")
local panes = require("tests.panes")
local actions = require("airtable.actions")
local api = require("airtable.api")
local compose = require("airtable.compose")
local config = require("airtable.config")
local focus = require("airtable.focus")
local honcho = require("honcho")
local picker_mod = require("airtable.picker")
local view = require("airtable.view")

local ID = "recAAAAAAAAAAAAAA"

local function snacks_pickers(source)
	return require("snacks").picker.get({ source = source })
end

describe("focus restore", function()
	local restores, session, fake, updates, comments

	local function wait_closed(source)
		return helpers.wait_for(function()
			return #snacks_pickers(source) == 0
		end, 2000)
	end

	local function wait_open(source)
		return helpers.wait_for(function()
			return #snacks_pickers(source) > 0
		end, 2000)
	end

	---In the Description pane.
	local function put_cursor(row, col)
		panes.enter(session, "editable_text")
		vim.api.nvim_win_set_cursor(0, { row, col })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
	end

	local function where()
		return {
			win = vim.api.nvim_get_current_win(),
			buf = vim.api.nvim_get_current_buf(),
			cursor = vim.api.nvim_win_get_cursor(0),
		}
	end

	before_each(function()
		helpers.setup()
		local _, restore_notify = helpers.capture_notifications()
		local _, restore_clipboard = helpers.capture_clipboard()
		updates, comments = {}, {}
		local record = helpers.record({ Title = "Fix login", Status = "Todo", Description = "Line 1\nLine 2", Estimate = 3 }, ID)
		restores = {
			restore_notify,
			restore_clipboard,
			helpers.stub(api, {
				get_fields = function(cb)
					cb(helpers.SCHEMA, nil)
				end,
				get_record = function(_, cb)
					cb(vim.deepcopy(record), nil)
				end,
				record_url = function(id, cb)
					cb("https://airtable.com/appTEST/tblTEST/" .. id, nil)
				end,
				update_record = function(_, fields, cb)
					table.insert(updates, fields)
					record.fields = vim.tbl_extend("force", record.fields, fields)
					cb(vim.deepcopy(record), nil)
				end,
				list_record_comments = function(_, cb)
					cb(comments, nil)
				end,
				whoami = function(cb)
					cb({ id = "usrME" }, nil)
				end,
			}),
			helpers.stub(vim.ui, {
				open = function() end,
			}),
		}
		compose._reset()
		vim.cmd("silent! only")
		vim.cmd("enew")
		view.open(ID)
		helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end)
		session = view.session(vim.api.nvim_get_current_buf())
	end)

	after_each(function()
		if fake then
			fake.restore()
			fake = nil
		end
		for _, p in ipairs(require("snacks").picker.get()) do
			p:close()
		end
		for _, win in ipairs(vim.api.nvim_list_wins()) do
			if vim.api.nvim_win_get_config(win).relative ~= "" then
				pcall(vim.api.nvim_win_close, win, true)
			end
		end
		vim.wait(30)
		if vim.api.nvim_buf_is_valid(session.buf) then
			vim.api.nvim_buf_delete(session.buf, { force = true })
		end
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	describe("focus.capture / restore", function()
		it("goes back to the window, the cursor and Normal mode", function()
			put_cursor(1, 2)
			local state = focus.capture()
			vim.cmd("vsplit")
			vim.cmd("enew")
			focus.restore(state)
			assert.same({ win = state.win, buf = view.pane(session, "editable_text").buf, cursor = { 1, 2 } }, where())
		end)

		it("starts Insert mode where it was, or at the end of the line", function()
			fake = helpers.fake_mode("i")
			put_cursor(1, 2)
			local state = focus.capture()
			assert.equals("i", state.mode)
			fake.set("n")
			focus.restore(state)
			assert.same({ "startinsert" }, fake.calls)

			fake.calls = {}
			fake.set("i")
			local line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
			state = focus.capture()
			state.cursor = { 1, #line }
			fake.set("n")
			focus.restore(state)
			assert.same({ "startinsert!" }, fake.calls)
		end)

		it("leaves Insert mode when it was Normal before", function()
			local state = focus.capture()
			fake = helpers.fake_mode("i")
			focus.restore(state)
			assert.same({ "stopinsert" }, fake.calls)
		end)

		it("does nothing when the window is gone", function()
			vim.cmd("vsplit")
			local state = focus.capture()
			vim.cmd("close")
			assert.has_no.errors(function()
				focus.restore(state)
			end)
		end)
	end)

	for _, mode in ipairs({ "n", "i" }) do
		local name = mode == "i" and "Insert" or "Normal"

		describe("in " .. name .. " mode", function()
			local before

			before_each(function()
				put_cursor(1, 2)
				before = where()
				if mode == "i" then
					--- A picker of an earlier test can leave the real Insert mode started.
					vim.cmd("stopinsert")
					vim.wait(20)
					fake = helpers.fake_mode("i")
				end
			end)

			local function assert_back()
				assert.same(before, where())
				if mode == "i" then
					assert.equals("startinsert", fake.calls[#fake.calls])
				end
			end

			it("record menu: cancelled with <Esc>", function()
				actions.open_buffer_menu(session)
				assert.is_true(wait_open("honcho_menu"))
				assert.are_not.equal(before.win, vim.api.nvim_get_current_win())
				snacks_pickers("honcho_menu")[1]:close()
				assert.is_true(wait_closed("honcho_menu"))
				assert.is_true(helpers.wait_for(function()
					return vim.api.nvim_get_current_win() == before.win
				end))
				vim.wait(30)
				assert_back()
			end)

			it("record menu: after copying the URL, opening the browser or a field's link", function()
				local items = actions.buffer_actions(session, { origin = focus.capture() })
				for _, id in ipairs({ "copy_url", "browser", "copy_field" }) do
					vim.cmd("vsplit")
					vim.cmd("enew")
					local split = vim.api.nvim_get_current_win()
					items[id].action()
					assert.equals(before.win, vim.api.nvim_get_current_win(), id)
					assert.same(before.cursor, vim.api.nvim_win_get_cursor(0), id)
					vim.api.nvim_win_close(split, true)
					vim.api.nvim_set_current_win(before.win)
				end
			end)

			it("help float: closed with q or <Esc>", function()
				actions.open_help(session, focus.capture())
				assert.are_not.equal(before.win, vim.api.nvim_get_current_win())
				vim.api.nvim_feedkeys("q", "x", false)
				assert_back()
				actions.open_help(session, focus.capture())
				vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "x", false)
				assert_back()
			end)

			it("comments float: closed with q, or by <CR>", function()
				comments = { { id = "c1", text = "hello", createdTime = "2026-03-12T10:00:00.000Z", author = { name = "Ann" } } }
				actions.buffer_actions(session, { origin = focus.capture() }).comments.action()
				assert.are_not.equal(before.win, vim.api.nvim_get_current_win())
				vim.api.nvim_feedkeys("q", "x", false)
				assert_back()
				actions.buffer_actions(session, { origin = focus.capture() }).comments.action()
				vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
				assert_back()
			end)

			describe("in the comments pane", function()
				before_each(function()
					comments = {
						{
							id = "c1",
							text = "hello @[usrME]",
							createdTime = "2026-03-12T10:00:00.000Z",
							author = { name = "Ann" },
							mentioned = { usrME = { id = "usrME", displayName = "Me" } },
						},
					}
					view.refresh(session)
					vim.wait(30)
					panes.enter(session, "comments")
					vim.api.nvim_win_set_cursor(0, { 2, 1 })
					vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
					before = where()
				end)

				it("record menu from <CR>: starts with the comment, cancelled with <Esc>", function()
					local first = actions.buffer_items(session)[1]
					assert.equals("Show comment", first.label)
					vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
					assert.is_true(wait_open("honcho_menu"))
					assert.are_not.equal(before.win, vim.api.nvim_get_current_win())
					snacks_pickers("honcho_menu")[1]:close()
					assert.is_true(wait_closed("honcho_menu"))
					assert.is_true(helpers.wait_for(function()
						return vim.api.nvim_get_current_win() == before.win
					end))
					vim.wait(30)
					assert_back()
				end)

				it("show comment float: the whole comment, closed with q or <Esc>", function()
					actions.buffer_actions(session, { origin = focus.capture() }).show_comment.action()
					assert.are_not.equal(before.win, vim.api.nvim_get_current_win())
					assert.same({ "@Ann · 12/03  @", "hello @Me" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
					assert.equals("editor", vim.api.nvim_win_get_config(0).relative)
					vim.api.nvim_feedkeys("q", "x", false)
					assert_back()
					actions.buffer_actions(session, { origin = focus.capture() }).show_comment.action()
					vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "x", false)
					assert_back()
				end)

				it("za folds the comment under the cursor and opens it again, the cursor staying", function()
					local pane = view.pane(session, "comments")
					vim.api.nvim_feedkeys("za", "x", false)
					assert.same({ "@Ann · 12/03  @  hello @Me" }, vim.api.nvim_buf_get_lines(pane.buf, 0, -1, false))
					assert.same({ 1, 0 }, vim.api.nvim_win_get_cursor(0))
					vim.api.nvim_feedkeys("za", "x", false)
					assert.same({ "@Ann · 12/03  @", "hello @Me" }, vim.api.nvim_buf_get_lines(pane.buf, 0, -1, false))
					assert.equals(vim.api.nvim_get_current_buf(), pane.buf)
				end)

				it("has no menu entry for a comment when the cursor is not on one", function()
					panes.enter(session, "editable_text")
					assert.are_not.equal("Show comment", actions.buffer_items(session)[1].label)
				end)
			end)

			it("edit float (a text field the buffer doesn't show): closed with q", function()
				local editable = vim.deepcopy(config.options.buffer.editable)
				table.insert(editable, { field = "Hours", type = "text" })
				helpers.setup({ buffer = { editable = editable } })
				local schema = vim.deepcopy(helpers.SCHEMA)
				schema.Hours = { type = "number" }
				local restore = helpers.stub(api, {
					get_fields = function(cb)
						cb(schema, nil)
					end,
				})
				actions.buffer_actions(session, { origin = focus.capture() })["edit:Hours"].action()
				assert.are_not.equal(before.win, vim.api.nvim_get_current_win())
				vim.cmd("stopinsert")
				vim.api.nvim_feedkeys("q", "x", false)
				restore()
				assert_back()
			end)

			it("edit float: closed by saving with the save key", function()
				local editable = vim.deepcopy(config.options.buffer.editable)
				table.insert(editable, { field = "Hours", type = "text" })
				helpers.setup({ buffer = { editable = editable } })
				local schema = vim.deepcopy(helpers.SCHEMA)
				schema.Hours = { type = "number" }
				local restore = helpers.stub(api, {
					get_fields = function(cb)
						cb(schema, nil)
					end,
				})
				actions.buffer_actions(session, { origin = focus.capture() })["edit:Hours"].action()
				vim.api.nvim_buf_set_lines(0, 0, -1, false, { "4" })
				vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(compose.SAVE_KEY, true, false, true), "x", false)
				restore()
				assert.same({ { Hours = 4 } }, updates)
				assert_back()
			end)

			it("select picker: cancelled", function()
				local entry = config.editable_entry("Status")
				view.edit(session, entry, focus.capture())
				assert.is_true(wait_open("honcho_choose"))
				snacks_pickers("honcho_choose")[1]:close()
				assert.is_true(wait_closed("honcho_choose"))
				assert.is_true(helpers.wait_for(function()
					return vim.api.nvim_get_current_win() == before.win
				end))
				vim.wait(30)
				assert_back()
			end)

			it("select picker: after picking a value", function()
				local entry = config.editable_entry("Status")
				view.edit(session, entry, focus.capture())
				assert.is_true(wait_open("honcho_choose"))
				snacks_pickers("honcho_choose")[1]:action("confirm")
				assert.is_true(wait_closed("honcho_choose"))
				assert.is_true(helpers.wait_for(function()
					return #updates == 1
				end))
				vim.wait(30)
				assert.equals(before.win, vim.api.nvim_get_current_win())
				assert.same(before.cursor, vim.api.nvim_win_get_cursor(0))
			end)
		end)
	end

	describe("the picker's menu", function()
		local function open_picker()
			local p = picker_mod.pick(config.get_picker(), function(callback)
				callback({ helpers.record({ Title = "One" }, "recAAAAAAAAAAAAAA"), helpers.record({ Title = "Two" }, "recBBBBBBBBBBBBBB") }, nil)
			end)
			helpers.wait_for(function()
				return p.shown and p.list:count() == 2
			end, 2000)
			return p
		end

		before_each(function()
			helpers.setup({
				pickers = { { name = "Mine", result_line = { { field = "Title" } } } },
				default_filter = "Mine",
			})
		end)

		it("gives the list its cursor back when cancelled from the list", function()
			local p = open_picker()
			p:focus("list")
			p.list:view(2)
			local list_win = vim.api.nvim_get_current_win()
			picker_mod.open_menu(p)
			assert.is_true(wait_open("honcho_menu"))
			snacks_pickers("honcho_menu")[1]:close()
			assert.is_true(wait_closed("honcho_menu"))
			assert.is_true(helpers.wait_for(function()
				return vim.api.nvim_get_current_win() == list_win
			end))
			vim.wait(30)
			assert.equals(list_win, vim.api.nvim_get_current_win())
			assert.equals(2, p.list.cursor)
		end)

		it("gives the input its focus back when cancelled from the input", function()
			local p = open_picker()
			p:focus("input")
			local input_win = vim.api.nvim_get_current_win()
			picker_mod.open_menu(p)
			assert.is_true(wait_open("honcho_menu"))
			snacks_pickers("honcho_menu")[1]:close()
			assert.is_true(wait_closed("honcho_menu"))
			assert.is_true(helpers.wait_for(function()
				return vim.api.nvim_get_current_win() == input_win
			end))
		end)

		it("refocuses the picker after an action that leaves it open (copy URL)", function()
			local p = open_picker()
			p:focus("list")
			p.list:view(2)
			local list_win = vim.api.nvim_get_current_win()
			local menu_items
			local restore = helpers.stub(honcho, {
				menu = function(_, found)
					menu_items = found
				end,
			})
			picker_mod.open_menu(p)
			restore()
			vim.cmd("vsplit")
			vim.cmd("enew")
			menu_items[4].action()
			assert.equals(list_win, vim.api.nvim_get_current_win())
			assert.equals(2, p.list.cursor)
		end)
	end)
end)
