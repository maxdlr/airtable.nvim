local helpers = require("tests.helpers")
local panes = require("tests.panes")
local actions = require("airtable.actions")
local api = require("airtable.api")
local compose = require("airtable.compose")
local launcher = require("airtable.launcher")
local honcho = require("honcho")
local view = require("airtable.view")

local function labels(items)
	return vim.tbl_map(function(i)
		return i.label
	end, items)
end

local function count(list, value)
	return #vim.tbl_filter(function(v)
		return v == value
	end, list)
end

describe("record buffer menu", function()
	local session, restores, server, updates, chose, schema

	---Goes to the pane showing `text`, on its line.
	local function goto_text(text)
		for _, pane in ipairs(session.panes) do
			local row = helpers.find_row(vim.api.nvim_buf_get_lines(pane.buf, 0, -1, false), text)
			if row then
				panes.enter(session, pane.id)
				vim.api.nvim_win_set_cursor(0, { row + 1, 0 })
				return
			end
		end
		error("no pane shows " .. text)
	end
	---The Status pill: the first row of the editable fields' pane.
	local function goto_status()
		panes.enter(session, "editable")
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
	end

	before_each(function()
		helpers.setup()
		local _, restore_notify = helpers.capture_notifications()
		compose._reset()
		updates, chose, schema = {}, nil, vim.deepcopy(helpers.SCHEMA)
		server = helpers.record({
			Title = "Fix login",
			Status = "Todo",
			Description = "Line 1\nLine 2",
			["PR link"] = "https://github.com/o/r/pull/1",
			Estimate = 3,
		})
		restores = {
			restore_notify,
			panes.stub_comments(api),
			helpers.stub(api, {
				get_fields = function(cb)
					cb(schema, nil)
				end,
				get_record = function(_, cb)
					cb(vim.deepcopy(server), nil)
				end,
				update_record = function(_, fields, cb)
					table.insert(updates, fields)
					server.fields = vim.tbl_extend("force", server.fields, fields)
					if cb then
						cb(vim.deepcopy(server), nil)
						return
					end
					return vim.deepcopy(server), nil
				end,
			}),
			helpers.stub(honcho, {
				choose = function(title, choices, opts, on_done)
					chose = { title = title, choices = choices, opts = opts }
					on_done(chose.answer or { "Done" })
				end,
			}),
		}
		view.open("recTEST1")
		helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end)
		session = view.session(vim.api.nvim_get_current_buf())
	end)

	after_each(function()
		vim.cmd("stopinsert")
		for _, win in ipairs(vim.api.nvim_list_wins()) do
			if vim.api.nvim_win_get_config(win).relative ~= "" then
				vim.api.nvim_win_close(win, true)
			end
		end
		if vim.api.nvim_buf_is_valid(session.buf) then
			vim.api.nvim_buf_delete(session.buf, { force = true })
		end
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	it("leads with the field under the cursor, without repeating it in its group", function()
		goto_text("Line 1")
		local l = labels(actions.buffer_items(session))
		assert.same({ "Edit Description", "Copy Description", "─────────── record" }, vim.list_slice(l, 1, 3))
		assert.equals(1, count(l, "Edit Description"))

		goto_status()
		l = labels(actions.buffer_items(session))
		assert.same({ "Status…", "Copy Status" }, vim.list_slice(l, 1, 2))
		assert.equals(1, count(l, "Status…"))
	end)

	it("offers to open a link in the field under the cursor", function()
		goto_text("https://github.com/o/r/pull/1")
		local items = actions.buffer_items(session)
		assert.same({ "Edit PR link", "Open link", "Copy PR link" }, vim.list_slice(labels(items), 1, 3))
		assert.equals("https://github.com/o/r/pull/1", items[2].desc)
	end)

	it("shows nothing about GitHub PRs without prs.nvim", function()
		assert.same({}, vim.fn.maparg("K", "n", false, true))
		assert.same({}, vim.fn.maparg("gb", "n", false, true))
		goto_text("https://github.com/o/r/pull/1")
		assert.equals(0, count(labels(actions.buffer_items(session)), "Open PR in a buffer"))
	end)

	it("with prs.nvim, shows a PR link on K and opens it in a buffer on gb or from the menu", function()
		local hovered, opened = 0, {}
		package.loaded["prs.hover"] = {
			parse_url = function(url)
				local repo, number = url:match("^https?://[^/]+/([^/]+/[^/]+)/pull/(%d+)")
				return repo, tonumber(number)
			end,
			at_cursor = function()
				hovered = hovered + 1
				return vim.api.nvim_get_current_line():find("/pull/", 1, true) ~= nil
			end,
		}
		package.loaded["prs"] = {
			view = function(number, repo)
				table.insert(opened, repo .. "#" .. number)
			end,
		}
		local ok, err = pcall(function()
			vim.api.nvim_buf_delete(session.buf, { force = true })
			view.open("recTEST1")
			helpers.wait_for(function()
				return view.session(vim.api.nvim_get_current_buf()) ~= nil
			end)
			session = view.session(vim.api.nvim_get_current_buf())
			local K = vim.fn.maparg("K", "n", false, true).callback
			local gb = vim.fn.maparg("gb", "n", false, true).callback

			goto_text("Estimate")
			assert.equals("K", K())
			gb()
			assert.same({}, opened)

			goto_text("https://github.com/o/r/pull/1")
			vim.api.nvim_win_set_cursor(0, { vim.fn.line("."), vim.fn.getline("."):find("https") + 3 })
			assert.equals("", K())
			assert.equals(2, hovered)
			gb()
			assert.same({ "o/r#1" }, opened)

			local items = actions.buffer_items(session)
			assert.same({ "Edit PR link", "Open link", "Open PR in a buffer" }, vim.list_slice(labels(items), 1, 3))
			assert.equals("o/r#1", items[3].desc)
			items[3].action()
			assert.same({ "o/r#1", "o/r#1" }, opened)
		end)
		package.loaded["prs.hover"] = nil
		package.loaded["prs"] = nil
		assert(ok, err)
	end)

	it("leaves an empty read-only field out: its pane is gone", function()
		assert.is_true(view.pane(session, "read_only_text").empty)
		assert.is_nil(view._views(session.buf)[1].wins["read_only_text"])
	end)

	it("picks a select value from its colored choices, current one preselected", function()
		goto_status()
		actions.buffer_items(session)[1].action()
		assert.equals("Status", chose.title)
		assert.same({ "Todo" }, chose.opts.selected)
		assert.is_false(chose.opts.multi)
		assert.equals("#F82B60", chose.choices[1].color)
		assert.same({ { Status = "Done" } }, updates)
	end)

	it("sends every value of a multiple select", function()
		schema.Status.type = "multipleSelects"
		server.fields.Status = { "Todo" }
		goto_status()
		actions.buffer_items(session)[1].action()
		assert.is_true(chose.opts.multi)
		assert.same({ { Status = { "Done" } } }, updates)
	end)

	it("edits a text field the buffer doesn't show in a float, <C-CR> saving it", function()
		local editable = vim.deepcopy(require("airtable.config").options.buffer.editable)
		table.insert(editable, { field = "Hours", type = "text" })
		helpers.setup({ buffer = { editable = editable } })
		schema.Hours = { type = "number" }
		session.record.fields.Hours = 2
		goto_text("Estimate")
		local item = vim.tbl_filter(function(i)
			return i.label == "Edit Hours"
		end, actions.buffer_items(session))[1]
		item.action()
		assert.same({ "2" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
		vim.cmd("stopinsert")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "4.5" })
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(compose.SAVE_KEY, true, false, true), "xt", false)
		assert.same({ { Hours = 4.5 } }, updates)
		assert.equals("editable", view.pane_of(vim.api.nvim_get_current_buf()).id)
		assert.equals(session, view.session(vim.api.nvim_get_current_buf()))
	end)
end)

describe("launcher", function()
	it("lists every picker with its own icon and color, then Resume", function()
		helpers.setup({
			default_filter = "Mine",
			pickers = {
				{ name = "Mine", result_line = { { field = "Title" } }, icon = "M", color = "#D1FF1B" },
				{ name = "Everyone", result_line = { { field = "Title" } }, desc = "the team" },
			},
		})
		local items = launcher.items()
		assert.same({ "Mine", "Everyone", "─────────── more", "Resume" }, labels(items))
		assert.same({ "M", "#D1FF1B", "default" }, { items[1].icon, items[1].color, items[1].desc })
		assert.equals("the team", items[2].desc)
	end)
end)
