local github = require("airtable.github")

describe("github.ref_at_cursor", function()
	after_each(function()
		package.loaded["prs.hover"] = nil
	end)

	it("takes an owner/repo#123 reference from prs.nvim", function()
		package.loaded["prs.hover"] = {
			ref_under_cursor = function()
				return "acme/api", 123
			end,
			parse_url = function()
				return nil
			end,
		}
		local repo, number = github.ref_at_cursor(nil)
		assert.equals("acme/api", repo)
		assert.equals(123, number)
	end)

	it("falls back to the URL when prs.nvim finds no reference", function()
		package.loaded["prs.hover"] = {
			ref_under_cursor = function()
				return nil
			end,
			parse_url = function(url)
				return url == "https://github.com/o/r/pull/1" and "o/r" or nil, 1
			end,
		}
		local repo, number = github.ref_at_cursor("https://github.com/o/r/pull/1")
		assert.equals("o/r", repo)
		assert.equals(1, number)
	end)

	it("reads the URL with an older prs.nvim that has no ref_under_cursor", function()
		package.loaded["prs.hover"] = {
			parse_url = function()
				return "o/r", 7
			end,
		}
		local repo, number = github.ref_at_cursor("https://github.com/o/r/pull/7")
		assert.equals("o/r", repo)
		assert.equals(7, number)
	end)

	it("finds nothing without prs.nvim", function()
		package.loaded["prs.hover"] = nil
		local saved = package.preload["prs.hover"]
		package.preload["prs.hover"] = function()
			error("not installed")
		end
		local repo = github.ref_at_cursor("https://github.com/o/r/pull/7")
		package.preload["prs.hover"] = saved
		assert.is_nil(repo)
	end)
end)

describe("github PR cue", function()
	local function pr(extra)
		return vim.tbl_extend("force", {
			state = "OPEN",
			is_draft = false,
			review_decision = "APPROVED",
			checks = { { state = "success" }, { state = "success" }, { state = "failure" } },
			reviewers = { { login = "julien", state = "APPROVED" }, { login = "sarah", state = "REQUESTED" } },
		}, extra or {})
	end

	local function text(chunks)
		return table.concat(vim.tbl_map(function(chunk)
			return chunk[1]
		end, chunks), "")
	end

	before_each(function()
		github.reset()
	end)

	after_each(function()
		package.loaded["prs.pr"] = nil
		package.loaded["prs.style"] = nil
		package.loaded["prs.hover"] = nil
	end)

	it("keeps the state, the check counts, the review and the reviewers of a PR", function()
		local info = github.info(pr())
		assert.equals("open", info.state)
		assert.same({ success = 2, failure = 1 }, info.counts)
		assert.equals("APPROVED", info.review)
		assert.same({ { login = "julien", state = "APPROVED" }, { login = "sarah", state = "REQUESTED" } }, info.reviewers)
		assert.equals("draft", github.info(pr({ is_draft = true })).state)
		assert.equals("merged", github.info(pr({ state = "MERGED" })).state)
	end)

	it("takes the icon and color of a state from prs.nvim when it has them", function()
		package.loaded["prs.style"] = {
			pr_state_style = function()
				return { icon = "P", color = "#3FB950" }
			end,
			review = function(state)
				return { icon = state == "APPROVED" and "+" or "?", hl = "DiagnosticOk" }
			end,
		}
		local info = github.info(pr())
		assert.same({ "P", "#3FB950" }, { info.icon, info.color })
		assert.matches("+julien %?sarah", text(github.cue_chunks(info)))
	end)

	it("draws it in full, then short for a narrow window", function()
		local info = github.info(pr())
		assert.equals("● open · CI ✓ 2 ✗ 1 · ✓ approved  ·julien ·sarah", text(github.cue_chunks(info)))
		assert.equals("● open · CI ✗ · ✓", text(github.cue_chunks(info, true)))
		info = github.info(pr({ checks = {}, review_decision = vim.NIL, reviewers = {} }))
		assert.equals("● open", text(github.cue_chunks(info)))
	end)

	it("fetches a PR once, in the background, and again after a reset", function()
		local calls, finish = 0, nil
		package.loaded["prs.pr"] = {
			fetch = function(_, _, cb)
				calls = calls + 1
				finish = cb
			end,
		}
		local seen = {}
		github.fetch("o/r", 1, function(info)
			table.insert(seen, info)
		end)
		github.fetch("o/r", 1, function(info)
			table.insert(seen, info)
		end)
		assert.equals(1, calls)
		assert.is_nil(github.cached("o/r", 1))
		finish(pr(), nil)
		assert.equals(2, #seen)
		assert.equals("open", github.cached("o/r", 1).state)
		github.fetch("o/r", 1, function() end)
		assert.equals(1, calls)
		github.reset()
		assert.is_nil(github.cached("o/r", 1))
	end)

	it("remembers a failed fetch as false, and ignores a fetch that a reset outran", function()
		local finish
		package.loaded["prs.pr"] = {
			fetch = function(_, _, cb)
				finish = cb
			end,
		}
		github.fetch("o/r", 2, function() end)
		github.reset()
		finish(pr(), nil)
		assert.is_nil(github.cached("o/r", 2))
		github.fetch("o/r", 2, function() end)
		finish(nil, { message = "boom" })
		assert.is_false(github.cached("o/r", 2))
	end)
end)

describe("github PR cue in the record view", function()
	local helpers = require("tests.helpers")
	local panes = require("tests.panes")
	local api = require("airtable.api")
	local view = require("airtable.view")
	local restores, columns, fetches

	before_each(function()
		columns = vim.o.columns
		github.reset()
		fetches = 0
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
			fetch = function(repo, number, cb)
				fetches = fetches + 1
				vim.schedule(function()
					cb({ state = "OPEN", checks = { { state = "success" } }, review_decision = "APPROVED", reviewers = {} }, nil)
				end)
			end,
		}
		helpers.setup()
		local _, restore_notify = helpers.capture_notifications()
		local server = helpers.record({ Title = "T", ["PR link"] = "https://github.com/o/r/pull/1" }, "recPRCUE")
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
		vim.o.columns = columns
		package.loaded["prs.pr"] = nil
		package.loaded["prs.hover"] = nil
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	---@param session AirtableSession
	---@return string? the cue after the PR link
	local function cue(session)
		local pane = panes.of_field(session, "PR link")
		local marks = vim.api.nvim_buf_get_extmarks(pane.buf, view.PR_NS, 0, -1, { details = true })
		if marks[1] then
			return table.concat(vim.tbl_map(function(chunk)
				return chunk[1]
			end, marks[1][4].virt_text), "")
		end
	end

	it("shows it after the link once fetched, short in a narrow window, and fetches once", function()
		vim.o.columns = 140
		view.open("recPRCUE")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		local session = view.session(vim.api.nvim_get_current_buf())
		assert.is_true(helpers.wait_for(function()
			return cue(session) ~= nil
		end))
		assert.equals("  ● open · CI ✓ 1 · ✓ approved", cue(session))
		vim.o.columns = 80
		vim.wait(20)
		view._sync()
		assert.equals("  ● open · CI ✓ · ✓", cue(session))
		assert.equals(1, fetches)
	end)

	it("shows nothing without prs.nvim: the link stays a URL", function()
		package.loaded["prs.hover"] = nil
		local saved = package.preload["prs.hover"]
		package.preload["prs.hover"] = function()
			error("not installed")
		end
		view.open("recPRCUE")
		assert.is_true(helpers.wait_for(function()
			return view.session(vim.api.nvim_get_current_buf()) ~= nil
		end))
		local session = view.session(vim.api.nvim_get_current_buf())
		vim.wait(30)
		package.preload["prs.hover"] = saved
		assert.is_nil(cue(session))
		assert.equals(0, fetches)
	end)
end)
