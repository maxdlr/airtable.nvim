local helpers = require("tests.helpers")

describe("test clipboard", function()
	it("is a Lua table, never the system clipboard", function()
		local clipboard, restore = helpers.capture_clipboard()
		assert.equals("airtable-test", vim.fn["provider#clipboard#Executable"]())
		vim.fn.setreg("+", "https://airtable.com/appTEST/tblTEST/recLEAK")
		assert.equals("https://airtable.com/appTEST/tblTEST/recLEAK", clipboard.text)
		assert.same({ "https://airtable.com/appTEST/tblTEST/recLEAK" }, _G.AIRTABLE_TEST_CLIPBOARD.lines)
		assert.equals("https://airtable.com/appTEST/tblTEST/recLEAK", vim.fn.getreg("+"))
		if vim.fn.executable("pbpaste") == 1 then
			assert.is_nil(vim.fn.system("pbpaste"):find("recLEAK", 1, true))
		end
		restore()
		assert.is_nil(clipboard.text)
	end)

	it("starts empty for each test that copies", function()
		local clipboard = helpers.capture_clipboard()
		assert.is_nil(clipboard.text)
	end)
end)
