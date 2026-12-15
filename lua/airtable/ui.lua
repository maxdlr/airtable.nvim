--- Highlight builders degrade to plain text on a bad color instead of breaking a render.

local M = {}

local hl_cache = {} ---@type table<string, string>

---@return string? normalized "7aa2f7", nil when not a hex color
local function normalize_hex(hex)
	local normalized = tostring(hex or ""):lower():gsub("^#", "")
	if not normalized:match("^%x%x%x%x%x%x$") then
		return nil
	end
	return normalized
end

local function is_bright(normalized)
	local r = tonumber(normalized:sub(1, 2), 16)
	local g = tonumber(normalized:sub(3, 4), 16)
	local b = tonumber(normalized:sub(5, 6), 16)
	return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.5
end

---@param color string? hex ("#7aa2f7") or highlight group
---@param fallback string?
---@return string
function M.fg(color, fallback)
	if not color or color == "" then
		return fallback or "Normal"
	end
	local normalized = normalize_hex(color)
	if not normalized then
		return color
	end
	local key = "fg" .. normalized
	if not hl_cache[key] then
		pcall(vim.api.nvim_set_hl, 0, "AirtableFg" .. normalized, { fg = "#" .. normalized })
		hl_cache[key] = "AirtableFg" .. normalized
	end
	return hl_cache[key]
end

--- With a black or white foreground, whichever reads on the color.
---@param color string hex
---@return string
function M.bg(color)
	local normalized = normalize_hex(color)
	if not normalized then
		return "Normal"
	end
	local key = "bg" .. normalized
	if not hl_cache[key] then
		pcall(vim.api.nvim_set_hl, 0, "AirtableBg" .. normalized, {
			fg = is_bright(normalized) and "#000000" or "#ffffff",
			bg = "#" .. normalized,
		})
		hl_cache[key] = "AirtableBg" .. normalized
	end
	return hl_cache[key]
end

--- Highlight groups are wiped by `:colorscheme`; recreate ours on the next use.
vim.api.nvim_create_autocmd("ColorScheme", {
	group = vim.api.nvim_create_augroup("airtable_ui", { clear = true }),
	callback = function()
		hl_cache = {}
	end,
})

--- Powerline rounded caps (U+E0B6 / U+E0B4).
local LEFT_CAP = "\238\130\182"
local RIGHT_CAP = "\238\130\180"

---A hex color as is; a highlight group by its foreground.
---@param color string hex or highlight group
---@return string? hex
local function resolve_hex(color)
	if normalize_hex(color) then
		return color
	end
	local ok, attrs = pcall(vim.api.nvim_get_hl, 0, { name = color, link = false })
	if ok and attrs and attrs.fg then
		return string.format("#%06x", attrs.fg)
	end
end

---@param text string
---@param color string hex or highlight group
---@return { [1]: string, [2]: string }[]
function M.pill(text, color)
	local hex = resolve_hex(color)
	if not hex then
		return { { " " .. text .. " ", "Normal" } }
	end
	return {
		{ LEFT_CAP, M.fg(hex) },
		{ " " .. text .. " ", M.bg(hex) },
		{ RIGHT_CAP, M.fg(hex) },
	}
end

---@return string?
function M.url_under_cursor()
	local line = vim.api.nvim_get_current_line()
	local cursor_col = vim.api.nvim_win_get_cursor(0)[2]
	for start_col, url in line:gmatch("()(https?://[^%s%)%]>\"']+)") do
		local end_col = start_col + #url - 1
		if cursor_col >= start_col - 1 and cursor_col <= end_col - 1 then
			return url
		end
	end
	return nil
end

return M
