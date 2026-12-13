describe("doc/airtable.txt", function()
	local doc

	before_each(function()
		local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
		doc = table.concat(vim.fn.readfile(root .. "/doc/airtable.txt"), "\n")
	end)

	it("documents every user command of plugin/airtable.lua", function()
		for _, name in ipairs({ "Airtable", "AirtableMenu", "AirtableResume" }) do
			assert.is_truthy(doc:find("*:" .. name .. "*", 1, true), "no help tag for :" .. name)
		end
	end)

	it("documents every public function", function()
		local airtable = require("airtable")
		for name, value in pairs(airtable) do
			if type(value) == "function" then
				assert.is_truthy(doc:find("*airtable." .. name .. "()*", 1, true), "no help tag for " .. name)
			end
		end
	end)

	it("documents every default option", function()
		local function walk(prefix, tbl)
			for key, value in pairs(tbl) do
				if type(key) == "string" then
					local path = prefix == "" and key or (prefix .. "." .. key)
					assert.is_truthy(doc:find(path, 1, true), "the help does not mention " .. path)
					if type(value) == "table" and key ~= "pickers" and key ~= "fields" and key ~= "name" then
						walk(path, value)
					end
				end
			end
		end
		walk("", require("airtable.config").options)
	end)

	it("keeps lines within 80 columns", function()
		for number, line in ipairs(vim.split(doc, "\n", { plain = true })) do
			assert.is_true(vim.fn.strdisplaywidth(line) <= 80, "line " .. number .. " is wider than 80 columns")
		end
	end)
end)
