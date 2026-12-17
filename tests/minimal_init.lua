--- Headless test environment: this plugin + plenary, nothing else from the user config.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local function find_plenary()
	local data = vim.fn.stdpath("data")
	local candidates = {
		vim.env.PLENARY_DIR or "",
		data .. "/site/pack/core/opt/plenary.nvim",
		data .. "/lazy/plenary.nvim",
		root .. "/.tests/plenary.nvim",
	}
	for _, path in ipairs(candidates) do
		if path and path ~= "" and vim.uv.fs_stat(path) then
			return path
		end
	end
	local dest = root .. "/.tests/plenary.nvim"
	vim.fn.system({ "git", "clone", "--depth=1", "https://github.com/nvim-lua/plenary.nvim", dest })
	return dest
end

--- A sibling checkout first: airtable is developed against the local honcho.
local function find_honcho()
	local candidates = {
		vim.env.HONCHO_DIR or "",
		vim.fs.joinpath(root, "..", "honcho.nvim"),
		vim.fn.stdpath("data") .. "/site/pack/core/opt/honcho.nvim",
		root .. "/.tests/honcho.nvim",
	}
	for _, path in ipairs(candidates) do
		if path and path ~= "" and vim.uv.fs_stat(path) then
			return path
		end
	end
	local dest = root .. "/.tests/honcho.nvim"
	vim.fn.system({ "git", "clone", "--depth=1", "https://github.com/maxdlr/honcho.nvim", dest })
	return dest
end

---@return string? snacks.nvim, from the user's plugins: pickers and menus run for real in the tests
local function find_snacks()
	local data = vim.fn.stdpath("data")
	local candidates = {
		vim.env.SNACKS_DIR or "",
		data .. "/site/pack/core/opt/snacks.nvim",
		data .. "/lazy/snacks.nvim",
		root .. "/.tests/snacks.nvim",
	}
	for _, path in ipairs(candidates) do
		if path ~= "" and vim.uv.fs_stat(path) then
			return path
		end
	end
end

---@return string? legolar.nvim, optional: without it the built-in pane layout runs alone
local function find_legolar()
	local candidates = {
		vim.env.LEGOLAR_DIR or "",
		vim.fs.joinpath(root, "..", "legolar.nvim"),
		vim.fn.stdpath("data") .. "/site/pack/core/opt/legolar.nvim",
	}
	for _, path in ipairs(candidates) do
		if path ~= "" and vim.uv.fs_stat(path) then
			return path
		end
	end
end

vim.opt.rtp:prepend(root)
vim.opt.rtp:prepend(find_plenary())
vim.opt.rtp:append(find_honcho())
local legolar = find_legolar()
if legolar and vim.env.AIRTABLE_NO_LEGOLAR ~= "1" then
	vim.opt.rtp:append(legolar)
end
local snacks = find_snacks()
if snacks then
	vim.opt.rtp:append(snacks)
end
vim.cmd("runtime plugin/plenary.vim")
vim.o.swapfile = false
vim.o.shadafile = "NONE"

--- The `+` and `*` registers are backed by a Lua table: the tests never touch the system
--- clipboard. See helpers.capture_clipboard.
_G.AIRTABLE_TEST_CLIPBOARD = { lines = {}, regtype = "v" }
local function fake_copy(lines, regtype)
	_G.AIRTABLE_TEST_CLIPBOARD = { lines = vim.deepcopy(lines), regtype = regtype }
end
local function fake_paste()
	return { _G.AIRTABLE_TEST_CLIPBOARD.lines, _G.AIRTABLE_TEST_CLIPBOARD.regtype }
end
vim.g.clipboard = {
	name = "airtable-test",
	copy = { ["+"] = fake_copy, ["*"] = fake_copy },
	paste = { ["+"] = fake_paste, ["*"] = fake_paste },
	cache_enabled = 0,
}
