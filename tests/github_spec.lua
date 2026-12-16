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
