local helpers = require("tests.helpers")
local api = require("airtable.api")
local comments = require("airtable.comments")
local focus = require("airtable.focus")

local function comment(id, day, author, text, mentioned)
	return {
		id = id,
		text = text,
		createdTime = string.format("2026-03-%02dT12:00:00.000Z", day),
		author = { name = author },
		mentioned = mentioned,
	}
end

describe("comments", function()
	local list, viewer, opened, restores, notified

	before_each(function()
		helpers.setup()
		local captured, restore_notify = helpers.capture_notifications()
		notified = captured
		viewer = { id = "usrME", email = "me@example.com" }
		opened = {}
		list = {
			comment("c1", 3, "Ann", "oldest"),
			comment("c2", 20, "Bob", "newest"),
			comment("c3", 10, "Cy", "hey @[usrME] look\nsecond line", { usrME = { id = "usrME", displayName = "Me" } }),
			comment("c4", 5, "Di", "mail", { usrX = { id = "usrX", email = "me@example.com", displayName = "Me2" } }),
			comment("c5", 15, "Ed", "for @[usrOTHER]", { usrOTHER = { id = "usrOTHER", displayName = "Zed" } }),
		}
		restores = {
			restore_notify,
			helpers.stub(api, {
				list_record_comments = function(_, cb)
					cb(list, nil)
				end,
				whoami = function(cb)
					cb(viewer, nil)
				end,
				record_url = function(id, cb)
					cb("https://airtable.com/appTEST/tblTEST/" .. id, nil)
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
		for _, win in ipairs(vim.api.nvim_list_wins()) do
			if vim.api.nvim_win_get_config(win).relative ~= "" then
				pcall(vim.api.nvim_win_close, win, true)
			end
		end
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	it("shows a loading toast at once, before the comments arrive", function()
		local pending
		local restore = helpers.stub(api, {
			list_record_comments = function(_, cb)
				pending = cb
			end,
		})
		comments.open("recX")
		local last = notified[#notified]
		restore()
		assert.is_not_nil(pending)
		assert.equals("Airtable · Loading", last.title)
		assert.equals("loading comments…", last.message)
	end)

	it("lists newest first, the ones mentioning the viewer (by id or email) before", function()
		local order = vim.tbl_map(function(entry)
			return entry.comment.id
		end, comments.sorted(list, viewer))
		assert.same({ "c3", "c4", "c2", "c5", "c1" }, order)
	end)

	it("sorts by date only when nobody is known", function()
		local order = vim.tbl_map(function(entry)
			return entry.comment.id
		end, comments.sorted(list, nil))
		assert.same({ "c2", "c5", "c3", "c4", "c1" }, order)
	end)

	it("shows author and DD/MM date, marks mentions and resolves them", function()
		local lines, marks = comments.layout(list, viewer)
		assert.same({ "@ 10/03  Cy", "    hey @Me look", "    second line", "", "@ 05/03  Di" }, vim.list_slice(lines, 1, 5))
		assert.equals("  20/03  Bob", lines[8])
		assert.equals("    for @Zed", lines[12])
		assert.equals("DiagnosticWarn", marks[1].opts.hl_group)
		assert.equals("AirtableSection", marks[3].opts.hl_group)
	end)

	it("opens a centered float with q and <Esc> closing it, the cursor going back", function()
		local origin = focus.capture()
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		comments.open("recAAAAAAAAAAAAAA", origin)
		local float = vim.api.nvim_get_current_win()
		local config = vim.api.nvim_win_get_config(float)
		assert.equals("editor", config.relative)
		assert.equals("Comments", vim.trim(config.title[1][1]))
		assert.equals("@ 10/03  Cy", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
		vim.api.nvim_feedkeys("q", "x", false)
		assert.is_false(vim.api.nvim_win_is_valid(float))
		assert.equals(origin.win, vim.api.nvim_get_current_win())
		comments.open("recAAAAAAAAAAAAAA", origin)
		vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "x", false)
		assert.equals(origin.win, vim.api.nvim_get_current_win())
	end)

	it("opens the record in the browser on <CR>", function()
		comments.open("recAAAAAAAAAAAAAA")
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert.same({ "https://airtable.com/appTEST/tblTEST/recAAAAAAAAAAAAAA" }, opened)
	end)

	it("still lists them when the viewer can't be found", function()
		restores[#restores + 1] = helpers.stub(api, {
			whoami = function(cb)
				cb(nil, { category = "API Error (403)", message = "no" })
			end,
		})
		comments.open("recAAAAAAAAAAAAAA")
		assert.equals("  20/03  Bob", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
	end)

	it("says so when there are no comments, without a float", function()
		list = {}
		local wins = #vim.api.nvim_list_wins()
		comments.open("recAAAAAAAAAAAAAA")
		assert.equals(wins, #vim.api.nvim_list_wins())
		assert.equals("Airtable · No Comments", notified[#notified].title)
	end)
end)
