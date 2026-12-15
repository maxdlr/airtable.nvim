local helpers = require("tests.helpers")
local api = require("airtable.api")

describe("api.whoami", function()
	local requests, restore_curl, answer

	before_each(function()
		helpers.setup()
		vim.fn.setenv("AIRTABLE_TOKEN", "patTEST")
		api._reset_cache()
		requests = {}
		answer = { status = 200, body = vim.json.encode({ id = "usrME", email = "me@example.com" }) }
		local curl = require("plenary.curl")
		restore_curl = helpers.stub(curl, {
			get = function(url, args)
				table.insert(requests, url)
				vim.schedule(function()
					args.callback(answer)
				end)
			end,
		})
	end)

	after_each(function()
		restore_curl()
		vim.fn.setenv("AIRTABLE_TOKEN", vim.NIL)
		api._reset_cache()
	end)

	it("asks Airtable in the background, once per session", function()
		local viewers = {}
		api.whoami(function(viewer)
			table.insert(viewers, viewer)
		end)
		assert.same({}, viewers)
		assert.is_true(helpers.wait_for(function()
			return #viewers == 1
		end))
		api.whoami(function(viewer)
			table.insert(viewers, viewer)
		end)
		assert.equals(2, #viewers)
		assert.same({ "https://api.airtable.com/v0/meta/whoami" }, requests)
		assert.equals("usrME", viewers[2].id)
	end)

	it("reports an error without caching it", function()
		answer = { status = 403, body = "no" }
		local err
		api.whoami(function(_, e)
			err = e
		end)
		assert.is_true(helpers.wait_for(function()
			return err ~= nil
		end))
		assert.equals("API Error (403)", err.category)
		answer = { status = 200, body = vim.json.encode({ id = "usrME" }) }
		local viewer
		api.whoami(function(v)
			viewer = v
		end)
		assert.is_true(helpers.wait_for(function()
			return viewer ~= nil
		end))
	end)
end)
