local helpers = require("tests.helpers")
local actions = require("airtable.actions")
local airtable = require("airtable")
local api = require("airtable.api")
local github = require("airtable.github")
local regions = require("airtable.regions")
local view = require("airtable.view")

local ID = "recAAAAAAAAAAAAAA"
local OTHER_ID = "recBBBBBBBBBBBBBB"

describe("record buffers", function()
	local restores, server, calls, notified, clipboard

	local function open(id, opts)
		view.open(id or ID, opts)
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		return view.session(vim.api.nvim_get_current_buf())
	end

	local function cursor_on(text)
		local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		vim.api.nvim_win_set_cursor(0, { helpers.find_row(lines, text) + 1, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
	end

	local function feed(keys)
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
	end

	before_each(function()
		helpers.setup()
		local captured, restore_notify = helpers.capture_notifications()
		local restore_clipboard
		clipboard, restore_clipboard = helpers.capture_clipboard()
		notified = captured
		calls = {}
		server = {
			[ID] = helpers.record({ Title = "Fix login", Status = "Todo", Description = "Line 1\nLine 2" }, ID),
			[OTHER_ID] = helpers.record({ Title = "Other", Description = "x" }, OTHER_ID),
		}
		restores = {
			restore_notify,
			restore_clipboard,
			helpers.stub(api, {
				get_fields = function(cb)
					cb(helpers.SCHEMA, nil)
				end,
				get_record = function(id, cb)
					cb(vim.deepcopy(server[id]), nil)
				end,
				record_url = function(id, cb)
					cb("https://airtable.com/appTEST/tblTEST/" .. id, nil)
				end,
				update_record = function(id, fields, callback)
					table.insert(calls, fields)
					server[id].fields = vim.tbl_extend("force", server[id].fields, fields)
					if callback then
						vim.schedule(function()
							callback(vim.deepcopy(server[id]), nil)
						end)
						return
					end
					return vim.deepcopy(server[id]), nil
				end,
			}),
		}
		vim.cmd("silent! only")
		vim.cmd("enew")
	end)

	after_each(function()
		vim.cmd("stopinsert")
		vim.cmd("silent! only")
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if view.session(buf) then
				pcall(vim.api.nvim_buf_delete, buf, { force = true })
			end
		end
		for i = #restores, 1, -1 do
			restores[i]()
		end
		github.reset()
	end)

	describe("public API", function()
		it("takes a record id out of a record URL, with or without a view", function()
			local url = "https://airtable.com/appTEST123456789/tblTEST123456789/" .. ID
			assert.equals(ID, airtable.parse_record_url(url))
			assert.equals(ID, airtable.parse_record_url("https://airtable.com/appX/tblY/viwZ/" .. ID .. "?blocks=hide"))
			assert.is_nil(airtable.parse_record_url("https://airtable.com/appX/tblY"))
			assert.is_nil(airtable.parse_record_url("https://github.com/o/r/pull/1"))
			assert.is_nil(airtable.parse_record_url("recAAAAAAAAAAAAAA"))
		end)

		it("opens a record from its id or its URL", function()
			airtable.open_record(ID)
			assert.equals(ID, view.session(vim.api.nvim_get_current_buf()).record_id)
			airtable.open_record("https://airtable.com/appX/tblY/" .. OTHER_ID)
			assert.equals(OTHER_ID, view.session(vim.api.nvim_get_current_buf()).record_id)
		end)

		it("says so when it gets neither", function()
			airtable.open_record("https://example.com")
			assert.equals("No Record", notified[#notified].title:match("No Record"))
		end)

		it("opens a record in a vertical split to the right", function()
			local first = vim.api.nvim_get_current_win()
			airtable.open_record(ID, { split = true })
			local win = vim.api.nvim_get_current_win()
			assert.are_not.equal(first, win)
			local col = function(w)
				return vim.api.nvim_win_get_position(w)[2]
			end
			assert.is_true(col(win) > col(first))
			assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
		end)
	end)

	describe("opening", function()
		it("focuses the window already showing the record instead of replacing the current one", function()
			open(ID)
			local record_win = vim.api.nvim_get_current_win()
			vim.cmd("rightbelow vsplit")
			vim.cmd("enew")
			local scratch_win = vim.api.nvim_get_current_win()
			local scratch_buf = vim.api.nvim_get_current_buf()
			open(ID)
			assert.equals(record_win, vim.api.nvim_get_current_win())
			assert.equals(scratch_buf, vim.api.nvim_win_get_buf(scratch_win))
		end)

		it("replaces the current window when no window shows the record", function()
			open(ID)
			local win = vim.api.nvim_get_current_win()
			open(OTHER_ID)
			assert.equals(win, vim.api.nvim_get_current_win())
			assert.equals(OTHER_ID, view.session(vim.api.nvim_get_current_buf()).record_id)
		end)

		it("has no `e` mapping any more: select editing is a menu action", function()
			local session = open()
			assert.same({}, vim.fn.maparg("e", "n", false, true))
			assert.is_not_nil(actions.buffer_actions(session)["edit:Status"])
		end)
	end)

	describe("copying", function()
		local function copied()
			return clipboard.text
		end

		it("copies the plain URL by default", function()
			local session = open()
			actions.buffer_actions(session).copy_url.action()
			assert.equals("https://airtable.com/appTEST/tblTEST/" .. ID, copied())
		end)

		it("copies [title](url) as markdown", function()
			helpers.setup({ copy_format = "markdown" })
			local session = open()
			actions.buffer_actions(session).copy_url.action()
			assert.equals("[Fix login](https://airtable.com/appTEST/tblTEST/" .. ID .. ")", copied())
		end)

		it("copies `title — url`", function()
			helpers.setup({ copy_format = "title_url" })
			local session = open()
			actions.buffer_actions(session).copy_url.action()
			assert.equals("Fix login — https://airtable.com/appTEST/tblTEST/" .. ID, copied())
		end)

		it("falls back to the URL for an untitled record", function()
			helpers.setup({ copy_format = "markdown" })
			local record = helpers.record({ Description = "x" }, ID)
			assert.equals("u", actions.link_text(record, "u"))
		end)

		it("copies several records one per line, in the same format", function()
			helpers.setup({ copy_format = "markdown" })
			actions.copy_records({ server[ID], server[OTHER_ID] })
			assert.equals(
				"[Fix login](https://airtable.com/appTEST/tblTEST/" .. ID .. ")\n[Other](https://airtable.com/appTEST/tblTEST/" .. OTHER_ID .. ")",
				copied()
			)
		end)

		it("rejects an unknown format and falls back to the URL", function()
			helpers.setup({ copy_format = "html" })
			assert.equals("url", require("airtable.config").options.copy_format)
			assert.is_truthy(notified[#notified].message:find("copy_format", 1, true))
		end)
	end)

	describe("`q`", function()
		it("saves pending edits, then closes the record and its window", function()
			local session = open()
			local record_win = vim.api.nvim_get_current_win()
			vim.cmd("rightbelow vsplit")
			vim.api.nvim_set_current_win(record_win)
			cursor_on("Line 1")
			feed("A!<Esc>")
			assert.is_true(require("airtable.autosave").is_dirty(session))
			feed("q")
			assert.same({ { Description = "Line 1!\nLine 2" } }, calls)
			assert.is_false(vim.api.nvim_buf_is_loaded(session.buf))
			assert.is_false(vim.bo[session.buf].buflisted)
			assert.equals(1, #vim.api.nvim_tabpage_list_wins(0))
		end)

		it("keeps the window when it is the last one", function()
			local session = open()
			local win = vim.api.nvim_get_current_win()
			cursor_on("## Description")
			feed("q")
			assert.is_false(vim.api.nvim_buf_is_loaded(session.buf))
			assert.is_true(vim.api.nvim_win_is_valid(win))
		end)

		it("stays open when the save fails", function()
			local session = open()
			cursor_on("Line 1")
			feed("A!<Esc>")
			local restore = helpers.stub(api, {
				update_record = function()
					return nil, { category = "API Error (500)", message = "boom" }
				end,
			})
			feed("q")
			restore()
			assert.is_true(vim.api.nvim_buf_is_loaded(session.buf))
			assert.is_truthy(vim.tbl_filter(function(n)
				return n.title == "Airtable · Not Saved"
			end, notified)[1])
		end)
	end)

	describe("folding with za", function()
		local function section_row(text)
			return helpers.find_row(vim.api.nvim_buf_get_lines(0, 0, -1, false), text) + 1
		end

		it("folds the section under the cursor into one line with a summary", function()
			local session = open()
			cursor_on("Line 1")
			feed("za")
			local first = section_row("## Description")
			assert.equals(first, vim.fn.foldclosed(first))
			assert.is_true(vim.fn.foldclosedend(first) > first)
			assert.equals(-1, vim.fn.foldclosed(section_row("# Fix login")))
			vim.api.nvim_win_set_cursor(0, { first, 0 })
			local text = vim.fn.foldtextresult(first)
			assert.matches("Description", text)
			assert.matches("Line 1", text)
			assert.matches("lines", text)
			assert.is_true(session.folded.description)
		end)

		it("unfolds on a second za", function()
			open()
			cursor_on("Line 1")
			feed("za")
			feed("za")
			assert.equals(-1, vim.fn.foldclosed(section_row("## Description")))
		end)

		it("leaves the text alone and editing still works around the fold", function()
			local session = open()
			local before = vim.api.nvim_buf_get_lines(0, 0, -1, false)
			cursor_on("Line 1")
			feed("za")
			assert.same(before, vim.api.nvim_buf_get_lines(0, 0, -1, false))
			cursor_on("# Fix login")
			vim.api.nvim_win_set_cursor(0, { 1, 2 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
			feed("A!<Esc>")
			assert.equals("# Fix login!", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
			assert.is_true(helpers.wait_for(function()
				return #calls == 1
			end))
			assert.same({ Title = "Fix login!" }, calls[1])
			assert.is_not_nil(regions.range)
			assert.is_true(vim.fn.foldclosed(section_row("## Description")) > 0)
			feed("za")
			cursor_on("Line 1")
			feed("A?<Esc>")
			assert.equals("Line 1?", vim.api.nvim_buf_get_lines(0, 0, -1, false)[section_row("Line 1")])
			assert.is_true(vim.api.nvim_buf_is_valid(session.buf))
		end)

		it("keeps a section folded across a refresh", function()
			local session = open()
			cursor_on("Line 1")
			feed("za")
			view.refresh(session)
			assert.is_true(helpers.wait_for(function()
				return vim.fn.foldclosed(section_row("## Description")) > 0
			end))
		end)

		it("folds nothing else when no section is folded", function()
			open()
			assert.equals(-1, vim.fn.foldclosed(section_row("## Description")))
			assert.equals("0", view.foldexpr(3))
		end)
	end)

	describe("help with ?", function()
		it("lists the keys and the menu actions in a centered float, q closing it", function()
			local session = open()
			local win = vim.api.nvim_get_current_win()
			cursor_on("Line 1")
			feed("?")
			local float = vim.api.nvim_get_current_win()
			assert.are_not.equal(win, float)
			local config = vim.api.nvim_win_get_config(float)
			assert.equals("editor", config.relative)
			local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
			for _, wanted in ipairs({ "<CR>", "za", "q ", "Open in split", "Copy record URL", "Edit Description" }) do
				assert.is_truthy(text:find(wanted, 1, true), wanted)
			end
			feed("q")
			assert.is_false(vim.api.nvim_win_is_valid(float))
			assert.equals(win, vim.api.nvim_get_current_win())
			assert.equals(session.buf, vim.api.nvim_get_current_buf())
		end)

		it("closes on <Esc> too and puts the cursor back", function()
			open()
			cursor_on("Line 2")
			local before = vim.api.nvim_win_get_cursor(0)
			feed("?")
			feed("<Esc>")
			assert.same(before, vim.api.nvim_win_get_cursor(0))
		end)
	end)

	describe("keys option", function()
		it("maps an action to a key in the record buffer, nothing by default", function()
			local session = open()
			assert.same({}, vim.fn.maparg("<leader>zs", "n", false, true))
			vim.api.nvim_buf_delete(session.buf, { force = true })
			helpers.setup({ keys = { open_split = "<leader>zs", ["edit:Status"] = "<leader>ze" } })
			session = open()
			assert.is_not_nil(vim.fn.maparg("<leader>zs", "n", false, true).callback)
			assert.is_not_nil(vim.fn.maparg("<leader>ze", "n", false, true).callback)
			vim.fn.maparg("<leader>zs", "n", false, true).callback()
			assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
		end)

		it("offers every action as a <Plug> mapping", function()
			require("airtable.keys").define_plugs()
			local session = open()
			for _, name in ipairs({
				"<Plug>(airtable-open-split)",
				"<Plug>(airtable-copy-url)",
				"<Plug>(airtable-browser)",
				"<Plug>(airtable-comments)",
				"<Plug>(airtable-refresh)",
				"<Plug>(airtable-help)",
				"<Plug>(airtable-fold)",
				"<Plug>(airtable-edit:Status)",
			}) do
				assert.is_not_nil(vim.fn.maparg(name, "n", false, true).callback, name)
			end
			vim.fn.maparg("<Plug>(airtable-copy-url)", "n", false, true).callback()
			assert.matches(ID, clipboard.text)
			assert.is_not_nil(session)
		end)

		it("tells when a <Plug> action is used outside a record buffer", function()
			require("airtable.keys").define_plugs()
			vim.cmd("enew")
			vim.fn.maparg("<Plug>(airtable-refresh)", "n", false, true).callback()
			assert.equals("Airtable · Not A Record", notified[#notified].title)
		end)
	end)

	describe("GitHub PR state", function()
		local fetches, finish, set_pr

		local function pr(overrides)
			return vim.tbl_extend("force", {
				state = "OPEN",
				is_draft = false,
				review_decision = "APPROVED",
				checks = { { state = "success" } },
			}, overrides or {})
		end

		before_each(function()
			fetches, finish = {}, {}
			package.loaded["prs.hover"] = {
				parse_url = function(url)
					local repo, number = (url or ""):match("^https?://[^/]+/([^/]+/[^/]+)/pull/(%d+)")
					return repo, tonumber(number)
				end,
				at_cursor = function()
					return false
				end,
			}
			package.loaded["prs.pr"] = {
				fetch = function(repo, number, callback)
					table.insert(fetches, repo .. "#" .. number)
					table.insert(finish, callback)
				end,
			}
			package.loaded["prs"] = { view = function() end }
			server[ID].fields["PR link"] = "https://github.com/o/r/pull/7"
			github.reset()
			set_pr = function(value, err)
				finish[#finish](value, err)
			end
		end)

		after_each(function()
			package.loaded["prs.hover"] = nil
			package.loaded["prs.pr"] = nil
			package.loaded["prs"] = nil
		end)

		local function marks(session)
			return vim.api.nvim_buf_get_extmarks(session.buf, view.PR_NS, 0, -1, { details = true })
		end

		it("fetches in the background and shows state, CI and review next to the link", function()
			local session = open()
			assert.same({ "o/r#7" }, fetches)
			assert.same({}, marks(session))
			set_pr(pr())
			assert.is_true(helpers.wait_for(function()
				return #marks(session) == 1
			end))
			local row = marks(session)[1][2]
			assert.matches("pull/7", vim.api.nvim_buf_get_lines(session.buf, row, row + 1, false)[1])
			assert.equals("  open · CI ✓ · approved", marks(session)[1][4].virt_text[1][1])
			assert.equals("Comment", marks(session)[1][4].virt_text[1][2])
		end)

		it("does not block opening the record while the PR loads", function()
			local session = open()
			assert.is_not_nil(session)
			assert.equals(0, #marks(session))
		end)

		it("fetches each PR once per session", function()
			local session = open()
			set_pr(pr({ state = "MERGED", review_decision = vim.NIL, checks = {} }))
			assert.is_true(helpers.wait_for(function()
				return #marks(session) == 1
			end))
			assert.equals("  merged", marks(session)[1][4].virt_text[1][1])
			vim.api.nvim_buf_delete(session.buf, { force = true })
			session = open()
			assert.same({ "o/r#7" }, fetches)
			assert.equals(1, #marks(session))
		end)

		it("shares one fetch between records linking the same PR", function()
			server[OTHER_ID].fields["PR link"] = "https://github.com/o/r/pull/7"
			local first = open(ID)
			local second = open(OTHER_ID)
			assert.same({ "o/r#7" }, fetches)
			set_pr(pr())
			assert.is_true(helpers.wait_for(function()
				return #marks(first) == 1 and #marks(second) == 1
			end))
		end)

		it("summarizes failing and pending CI, drafts and requested changes", function()
			assert.equals("draft · CI ✗", github.summarize(pr({ is_draft = true, review_decision = vim.NIL, checks = { { state = "failure" }, { state = "success" } } })))
			assert.equals("open · CI … · changes requested", github.summarize(pr({ review_decision = "CHANGES_REQUESTED", checks = { { state = "pending" } } })))
			assert.equals("closed", github.summarize(pr({ state = "CLOSED", review_decision = vim.NIL, checks = {} })))
		end)

		it("shows nothing when the fetch fails, and does not retry on its own", function()
			local session = open()
			set_pr(nil, { message = "no gh" })
			vim.wait(50)
			assert.same({}, marks(session))
			assert.same({ "o/r#7" }, fetches)
		end)

		it("shows nothing without prs.nvim", function()
			package.loaded["prs.hover"] = nil
			package.loaded["prs.pr"] = nil
			package.preload["prs.hover"] = nil
			local session = open()
			assert.same({}, marks(session))
			assert.same({}, fetches)
		end)

		it("refetches after a refresh", function()
			local session = open()
			set_pr(pr())
			assert.is_true(helpers.wait_for(function()
				return #marks(session) == 1
			end))
			view.refresh(session)
			assert.is_true(helpers.wait_for(function()
				return #fetches == 2
			end))
		end)
	end)
end)
