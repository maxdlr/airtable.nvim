local helpers = require("tests.helpers")
local airtable = require("airtable")
local api = require("airtable.api")
local hover = require("airtable.hover")

local ID = "recAAAAAAAAAAAAAA"

local function floats()
	return vim.tbl_filter(function(win)
		return vim.api.nvim_win_get_config(win).relative ~= ""
	end, vim.api.nvim_list_wins())
end

local function float_lines()
	local win = floats()[1]
	return win and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false) or {}
end

describe("hover_record", function()
	local restores, notified, restore_notify, gets, pending, answer

	before_each(function()
		helpers.setup()
		hover._reset()
		notified, restore_notify = helpers.capture_notifications()
		gets, pending = 0, {}
		answer = { record = helpers.record({ Title = "Fix login", Status = "Doing", Description = "line" }, ID) }
		restores = {
			helpers.stub(api, {
				get_record = function(_, callback)
					gets = gets + 1
					table.insert(pending, function()
						callback(answer.record, answer.err)
					end)
				end,
				get_fields = function(callback)
					vim.schedule(function()
						callback(helpers.SCHEMA, nil)
					end)
				end,
			}),
		}
		vim.cmd("silent! only")
		vim.cmd("enew")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "see the record here", "second" })
		vim.api.nvim_win_set_cursor(0, { 1, 4 })
	end)

	after_each(function()
		for _, win in ipairs(floats()) do
			pcall(vim.api.nvim_win_close, win, true)
		end
		restore_notify()
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	local function resolve()
		pending[#pending]()
	end

	it("shows a loading line, then the record, without moving the focus", function()
		local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		airtable.hover_record("https://airtable.com/appX/tblY/" .. ID)
		assert.equals("Loading " .. ID .. "…", float_lines()[1])
		resolve()
		assert.is_true(helpers.wait_for(function()
			return float_lines()[1] == "# Fix login"
		end))
		assert.truthy(table.concat(float_lines(), "\n"):find("line", 1, true))
		assert.equals(win, vim.api.nvim_get_current_win())
		assert.equals(buf, vim.api.nvim_get_current_buf())
		assert.same({ 1, 4 }, vim.api.nvim_win_get_cursor(0))
		assert.equals("n", vim.api.nvim_get_mode().mode)
	end)

	it("uses the cache, focuses the float on a second call and closes on q with focus back", function()
		local win = vim.api.nvim_get_current_win()
		airtable.hover_record(ID)
		resolve()
		assert.is_true(helpers.wait_for(function()
			return float_lines()[1] == "# Fix login"
		end))
		airtable.hover_record(ID)
		assert.equals(1, gets)
		local float = floats()[1]
		assert.equals(float, vim.api.nvim_get_current_win())
		vim.api.nvim_feedkeys("q", "xt", false)
		assert.is_true(helpers.wait_for(function()
			return #floats() == 0
		end))
		assert.equals(win, vim.api.nvim_get_current_win())
		assert.same({ 1, 4 }, vim.api.nvim_win_get_cursor(0))
	end)

	it("closes when the cursor moves away", function()
		airtable.hover_record(ID)
		resolve()
		assert.is_true(helpers.wait_for(function()
			return float_lines()[1] == "# Fix login"
		end))
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
		assert.is_true(helpers.wait_for(function()
			return #floats() == 0
		end))
	end)

	it("shows nothing when the cursor moved before the record arrived", function()
		airtable.hover_record(ID)
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
		resolve()
		vim.wait(50)
		assert.same({}, floats())
	end)

	it("cuts a long description", function()
		local long = table.concat(vim.tbl_map(tostring, vim.fn.range(1, 60)), "\n")
		answer.record = helpers.record({ Title = "T", Description = long }, ID)
		airtable.hover_record(ID)
		resolve()
		assert.is_true(helpers.wait_for(function()
			return float_lines()[1] == "# T"
		end))
		local lines = float_lines()
		assert.is_true(#lines <= 17)
		assert.equals("…", lines[#lines])
	end)

	it("notifies once on an API error and closes the loading float", function()
		answer = { err = { category = "Missing Token", message = "no token" } }
		airtable.hover_record(ID)
		resolve()
		assert.is_true(helpers.wait_for(function()
			return #notified == 1
		end))
		assert.equals("Airtable · Missing Token", notified[1].title)
		assert.same({}, floats())
	end)

	it("says so when it gets neither an id nor a URL", function()
		airtable.hover_record("https://example.com")
		assert.equals(0, gets)
		assert.equals(1, #notified)
	end)
end)
