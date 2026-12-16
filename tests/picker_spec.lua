local helpers = require("tests.helpers")
local airtable = require("airtable")
local api = require("airtable.api")
local config = require("airtable.config")
local picker_mod = require("airtable.picker")
local view = require("airtable.view")

local ID1, ID2, ID3 = "recAAAAAAAAAAAAAA", "recBBBBBBBBBBBBBB", "recCCCCCCCCCCCCCC"

---@return snacks.Picker?
local function active_picker()
	return require("snacks").picker.get({ source = "airtable_test" })[1] or require("snacks").picker.get()[1]
end

describe("record picker", function()
	local restores, records, fetch_done, picks, urls, clipboard

	local function open_picker(opts)
		local picker = config.get_picker()
		local p = picker_mod.pick(picker, function(callback)
			fetch_done = function()
				callback(vim.deepcopy(records), nil)
			end
			if not (opts and opts.manual) then
				fetch_done()
			end
		end, opts)
		return p
	end

	before_each(function()
		helpers.setup({
			pickers = { { name = "Mine", result_line = { { field = "Title" }, { field = "Status" } } } },
			default_filter = "Mine",
		})
		records = {
			helpers.record({ Title = "First", Status = "Todo" }, ID1),
			helpers.record({ Title = "Second", Status = "Done" }, ID2),
			helpers.record({ Title = "Third" }, ID3),
		}
		picks, urls = {}, {}
		local _, restore_notify = helpers.capture_notifications()
		local restore_clipboard
		clipboard, restore_clipboard = helpers.capture_clipboard()
		restores = {
			restore_notify,
			restore_clipboard,
			helpers.stub(api, {
				get_fields = function(cb)
					cb(helpers.SCHEMA, nil)
				end,
				get_record = function(id, cb)
					cb(helpers.record({ Title = "T " .. id }, id), nil)
				end,
				record_url = function(id, cb)
					table.insert(urls, id)
					cb("https://airtable.com/appTEST/tblTEST/" .. id, nil)
				end,
			}),
		}
		vim.cmd("silent! only")
	end)

	after_each(function()
		for _, p in ipairs(require("snacks").picker.get()) do
			p:close()
		end
		vim.wait(30)
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if view.session(buf) then
				pcall(vim.api.nvim_buf_delete, buf, { force = true })
			end
		end
		for i = #restores, 1, -1 do
			restores[i]()
		end
	end)

	local function ready(p, count)
		return helpers.wait_for(function()
			return not p.closed and p.list:count() == (count or 3) and p.shown
		end, 2000)
	end

	local function title(p)
		return p.title
	end

	describe("title", function()
		it("shows the count once loaded", function()
			local p = open_picker()
			assert.is_true(ready(p))
			assert.is_true(helpers.wait_for(function()
				return title(p) == "Mine · 3"
			end))
		end)

		it("shows a spinner, not a modal, while loading, then stops its timer", function()
			local before = #vim.api.nvim_list_wins()
			local p = open_picker({ manual = true })
			assert.is_true(helpers.wait_for(function()
				return title(p):find("Mine ", 1, true) == 1 and title(p) ~= "Mine"
			end))
			assert.is_nil(title(p):find("·", 1, true))
			for _, win in ipairs(vim.api.nvim_list_wins()) do
				local cfg = vim.api.nvim_win_get_config(win)
				local ft = vim.bo[vim.api.nvim_win_get_buf(win)].filetype
				if cfg.relative ~= "" and cfg.focusable == false and not ft:find("^snacks") then
					error("a loading modal is shown")
				end
			end
			assert.is_true(#vim.api.nvim_list_wins() >= before)
			fetch_done()
			assert.is_true(helpers.wait_for(function()
				return title(p) == "Mine · 3"
			end))
			local settled = title(p)
			vim.wait(250)
			assert.equals(settled, title(p))
		end)

		it("closes the picker and notifies when the fetch fails", function()
			local notified, restore = helpers.capture_notifications()
			local p = picker_mod.pick(config.get_picker(), function(callback)
				callback(nil, { category = "API Error (500)", message = "boom" })
			end)
			assert.is_true(helpers.wait_for(function()
				return p.closed
			end))
			restore()
			assert.equals("boom", notified[#notified].message)
			assert.equals(vim.log.levels.ERROR, notified[#notified].level)
		end)

		it("shows the window at once, with the spinner, before any record arrives", function()
			fetch_done = nil
			local p = open_picker({ manual = true })
			assert.is_true(helpers.wait_for(function()
				return p.shown and not p.closed
			end))
			assert.equals(0, p.list:count())
			assert.is_true(helpers.wait_for(function()
				return title(p):find("Mine ", 1, true) == 1 and title(p) ~= "Mine"
			end))
			assert.is_true(helpers.wait_for(function()
				return fetch_done ~= nil
			end))
			fetch_done()
			assert.is_true(ready(p))
		end)

		it("shows 'no records' in the title and still notifies when the fetch is empty", function()
			local notified, restore = helpers.capture_notifications()
			records = {}
			fetch_done = nil
			local p = open_picker({ manual = true })
			assert.is_true(helpers.wait_for(function()
				return fetch_done ~= nil
			end))
			fetch_done()
			assert.is_true(helpers.wait_for(function()
				return title(p) == "Mine · no records" and p.shown
			end))
			restore()
			assert.is_falsy(p.closed)
			assert.equals("Airtable · No Records", notified[#notified].title)
		end)

		it("shows the window at once when opened from the launcher menu", function()
			local fetch
			local restores_fetch = helpers.stub(api, {
				list_records = function(_, _, callback)
					fetch = callback
				end,
			})
			local restore_menu = helpers.stub(require("honcho"), {
				menu = function(_, items)
					items[1].action()
				end,
			})
			airtable.menu()
			restore_menu()
			local p
			assert.is_true(helpers.wait_for(function()
				p = active_picker()
				return p ~= nil
			end))
			assert.is_true(helpers.wait_for(function()
				return p.shown and not p.closed and fetch ~= nil
			end))
			assert.equals(0, p.list:count())
			assert.is_true(helpers.wait_for(function()
				return title(p):find("Mine ", 1, true) == 1 and title(p) ~= "Mine"
			end))
			fetch(vim.deepcopy(records), nil)
			restores_fetch()
			assert.is_true(ready(p))
		end)

		it("stops the spinner when the picker is gone before the fetch ends", function()
			fetch_done = nil
			local p = open_picker({ manual = true })
			assert.is_true(helpers.wait_for(function()
				return fetch_done ~= nil and p.shown
			end))
			p:close()
			vim.wait(250)
			local settled = title(p)
			vim.wait(250)
			assert.equals("Mine", settled)
			fetch_done()
			vim.wait(50)
		end)
	end)

	describe("selection and copying", function()
		it("copies every selected record's URL, one per line, in copy_format", function()
			helpers.setup({
				copy_format = "markdown",
				pickers = { { name = "Mine", result_line = { { field = "Title" } } } },
				default_filter = "Mine",
			})
			local p = open_picker()
			assert.is_true(ready(p))
			p.list:select({ text = "x", record = records[1] }, nil)
			local items = p:items()
			p.list:set_selected({ items[1], items[3] })
			assert.equals(2, #p:selected())
			local menu_items
			local honcho = require("honcho")
			local restore = helpers.stub(honcho, {
				menu = function(_, found)
					menu_items = found
				end,
			})
			p:action("confirm")
			restore()
			local labels = vim.tbl_map(function(i)
				return i.label
			end, menu_items)
			assert.is_truthy(vim.tbl_contains(labels, "Copy 2 URLs"))
			local copy = vim.tbl_filter(function(i)
				return i.label == "Copy 2 URLs"
			end, menu_items)[1]
			copy.action()
			assert.equals(
				"[First](https://airtable.com/appTEST/tblTEST/" .. ID1 .. ")\n[Third](https://airtable.com/appTEST/tblTEST/" .. ID3 .. ")",
				clipboard.text
			)
		end)

		it("offers no multi-copy without a selection, and Open in split in the menu", function()
			local p = open_picker()
			assert.is_true(ready(p))
			local menu_items
			local restore = helpers.stub(require("honcho"), {
				menu = function(_, found)
					menu_items = found
				end,
			})
			p:action("confirm")
			restore()
			local labels = vim.tbl_map(function(i)
				return i.label
			end, menu_items)
			assert.same({ "Open record", "Open in split", "Open in browser", "Copy record URL" }, vim.list_slice(labels, 1, 4))
			assert.is_nil(vim.tbl_contains(labels, "Copy 0 URLs") and true or nil)
		end)

		it("opens the record in a split from the menu, closing the picker", function()
			local p = open_picker()
			assert.is_true(ready(p))
			local menu_items
			local restore = helpers.stub(require("honcho"), {
				menu = function(_, found)
					menu_items = found
				end,
			})
			p:action("confirm")
			restore()
			local split = vim.tbl_filter(function(i)
				return i.label == "Open in split"
			end, menu_items)[1]
			local first = vim.api.nvim_get_current_win()
			split.action()
			assert.is_true(p.closed)
			assert.is_true(helpers.wait_for(function()
				return view.session(vim.api.nvim_get_current_buf()) ~= nil
			end))
			assert.are_not.equal(first, vim.api.nvim_get_current_win())
			local tiled = vim.tbl_filter(function(win)
				return vim.api.nvim_win_get_config(win).relative == ""
			end, vim.api.nvim_tabpage_list_wins(0))
			assert.equals(2, #tiled)
		end)
	end)

	describe("searching by link", function()
		local function type_query(p, text)
			p.input:set(text, text)
			vim.wait(50)
		end

		it("opens the record whose URL is in the query, when nothing matches", function()
			local p = open_picker()
			assert.is_true(ready(p))
			type_query(p, "https://airtable.com/appX/tblY/" .. ID2)
			p:action("confirm")
			assert.is_true(p.closed)
			assert.is_true(helpers.wait_for(function()
				local session = view.session(vim.api.nvim_get_current_buf())
				return session and session.record_id == ID2
			end))
		end)

		it("opens the record whose rec id is in the query", function()
			local p = open_picker()
			assert.is_true(ready(p))
			type_query(p, ID3)
			p:action("confirm")
			assert.is_true(helpers.wait_for(function()
				local session = view.session(vim.api.nvim_get_current_buf())
				return session and session.record_id == ID3
			end))
		end)

		it("does not take a plain word starting with rec for an id", function()
			local link = require("airtable.link")
			assert.is_nil(link.find("record"))
			assert.is_nil(link.find("recent changes"))
			assert.equals(ID1, link.find("see " .. ID1 .. " please"))
		end)
	end)

	describe("pick_record", function()
		it("calls on_pick with the id and URL instead of the menu", function()
			local menu_called = false
			local restore = helpers.stub(require("honcho"), {
				menu = function()
					menu_called = true
				end,
			})
			local p = open_picker({
				on_pick = function(id, url)
					table.insert(picks, { id, url })
				end,
			})
			assert.is_true(ready(p))
			p:action("confirm")
			restore()
			assert.is_false(menu_called)
			assert.same({ { ID1, "https://airtable.com/appTEST/tblTEST/" .. ID1 } }, picks)
			assert.is_true(p.closed)
		end)

		it("opens the default picker, or a named one, through the public function", function()
			local seen
			local restore = helpers.stub(picker_mod, {
				pick = function(picker, _, opts)
					seen = { name = picker.name, on_pick = opts.on_pick }
				end,
			})
			local function on_pick() end
			airtable.pick_record(nil, on_pick)
			assert.same({ name = "Mine", on_pick = on_pick }, seen)
			helpers.setup({
				pickers = {
					{ name = "Mine", result_line = { { field = "Title" } } },
					{ name = "All", result_line = { { field = "Title" } } },
				},
				default_filter = "Mine",
			})
			airtable.pick_record({ picker = "All" }, on_pick)
			restore()
			assert.equals("All", seen.name)
		end)

		it("picks a pasted record URL", function()
			local p = open_picker({
				on_pick = function(id, url)
					table.insert(picks, { id, url })
				end,
			})
			assert.is_true(ready(p))
			p.input:set("https://airtable.com/appX/tblY/" .. ID2, "https://airtable.com/appX/tblY/" .. ID2)
			vim.wait(50)
			p:action("confirm")
			assert.same({ { ID2, "https://airtable.com/appTEST/tblTEST/" .. ID2 } }, picks)
		end)
	end)

	describe("keys option", function()
		it("binds picker actions to keys of the list and the input", function()
			helpers.setup({
				keys = { open_split = "<C-s>", copy_url = "<C-y>", ["edit:Status"] = "<C-e>", copy_urls = "<C-u>" },
				pickers = { { name = "Mine", result_line = { { field = "Title" } } } },
				default_filter = "Mine",
			})
			local p = open_picker()
			assert.is_true(ready(p))
			local function bound(buf, lhs)
				for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
					if map.lhs:lower() == lhs:lower() then
						return true
					end
				end
				return false
			end
			assert.is_true(bound(p.list.win.buf, "<C-s>"))
			assert.is_true(bound(p.list.win.buf, "<C-y>"))
			assert.is_true(bound(p.input.win.buf, "<C-s>"))
			assert.is_not_nil(p.opts.actions.airtable_open_split)
			assert.is_not_nil(p.opts.actions.airtable_copy_url)
			p.opts.actions.airtable_copy_url(p, p:current())
			assert.equals("https://airtable.com/appTEST/tblTEST/" .. ID1, clipboard.text)
		end)

		it("binds nothing by default", function()
			local p = open_picker()
			assert.is_true(ready(p))
			assert.is_nil(p.opts.actions.airtable_open_split)
		end)
	end)
end)
