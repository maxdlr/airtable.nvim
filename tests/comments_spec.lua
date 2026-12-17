local helpers = require("tests.helpers")
local api = require("airtable.api")
local comments = require("airtable.comments")
local format = require("airtable.format")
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

	it("draws a thread: @author · age, the text under it, mentions resolved and marked", function()
		local lines, marks, spans = comments.layout(list, viewer, { folded = {} })
		assert.same({
			"@Cy · 10/03  @",
			"hey @Me look",
			"second line",
			"",
			"@Di · 05/03  @",
			"mail",
			"",
			"@Bob · 20/03",
			"newest",
			"",
			"@Ed · 15/03  for @Zed",
			"",
			"@Ann · 03/03  oldest",
		}, lines)
		local function groups(row)
			return vim.tbl_map(function(mark)
				return mark.opts.hl_group or mark.opts.virt_text[1][2]
			end, vim.tbl_filter(function(mark)
				return mark.line == row
			end, marks))
		end
		assert.same({ "AirtableMention", "AirtablePerson", "AirtableCue", "AirtableMention" }, groups(0))
		assert.is_true(vim.tbl_contains(groups(1), "AirtableMention"))
		assert.is_true(vim.tbl_contains(groups(8), "AirtableThread"))
		assert.same({ "c3", 0, 2, false, true }, { spans[1].id, spans[1].first, spans[1].last, spans[1].folded, spans[1].mention })
	end)

	it("folds the comments after the third, and the very long ones, to their first line", function()
		local long = {}
		for i = 1, comments.LONG + 1 do
			long[i] = "line " .. i
		end
		list[2].text = table.concat(long, "\n")
		local lines, marks, spans = comments.layout(list, viewer)
		local folded = vim.tbl_map(function(span)
			return span.folded
		end, spans)
		assert.same({ false, false, true, true, true }, folded)
		assert.equals("@Bob · 20/03  line 1", lines[8])
		local bar = vim.tbl_filter(function(mark)
			return mark.line == 7 and mark.opts.virt_text
		end, marks)[1]
		assert.equals("▸ ", bar.opts.virt_text[1][1])
		local opened = comments.layout(list, viewer, { folded = { c2 = false, c1 = false } })
		assert.is_true(vim.tbl_contains(opened, "line " .. (comments.LONG + 1)))
		assert.is_true(vim.tbl_contains(opened, "oldest"))
	end)

	it("says how old a comment is, shortly", function()
		local now = os.time()
		local function ago(seconds)
			return comments.age(os.date("!%Y-%m-%dT%H:%M:%S.000Z", now - seconds), now)
		end
		assert.equals("now", ago(5))
		assert.equals("5m", ago(300))
		assert.equals("2h", ago(7200))
		assert.equals("yesterday", ago(86400 + 60))
		assert.equals(format.date(os.date("!%Y-%m-%dT%H:%M:%S.000Z", now - 5 * 86400), "short_date", now), ago(5 * 86400))
		assert.equals("", comments.age(nil))
	end)

	it("counts the comments, the ones mentioning the viewer, and the newest", function()
		local stats = comments.stats(list, viewer, os.time())
		assert.same({ 5, 2, "@Bob" }, { stats.total, stats.mentions, stats.last.author })
		assert.same({ total = 0, mentions = 0 }, comments.stats({}, viewer))
	end)

	it("opens a centered float with q and <Esc> closing it, the cursor going back", function()
		local origin = focus.capture()
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		comments.open("recAAAAAAAAAAAAAA", origin)
		local float = vim.api.nvim_get_current_win()
		local config = vim.api.nvim_win_get_config(float)
		assert.equals("editor", config.relative)
		assert.equals("Comments", vim.trim(config.title[1][1]))
		assert.equals("@Cy · 10/03  @", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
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
		assert.equals("@Bob · 20/03", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
	end)

	it("says so when there are no comments, without a float", function()
		list = {}
		local wins = #vim.api.nvim_list_wins()
		comments.open("recAAAAAAAAAAAAAA")
		assert.equals(wins, #vim.api.nvim_list_wins())
		assert.equals("Airtable · No Comments", notified[#notified].title)
	end)
end)
