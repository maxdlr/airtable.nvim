--- Shared look: highlight groups, menu colors and icons, select-choice colors, and how
--- a field key is rendered.

local M = {}

---Menu rows by what they do: highlight groups, so any colorscheme works.
M.MENU = {
	navigate = "AirtableMenuNavigate",
	edit = "AirtableMenuEdit",
	browser = "AirtableMenuBrowser",
	copy = "AirtableMenuCopy",
	muted = "AirtableMenuMuted",
}

---@type table<string, string> group -> theme group it is linked to
local LINKS = {
	AirtableMenuNavigate = "Function",
	AirtableMenuEdit = "DiagnosticWarn",
	AirtableMenuBrowser = "DiagnosticHint",
	AirtableMenuCopy = "String",
	AirtableMenuMuted = "Comment",
	AirtableValue1 = "Function",
	AirtableValue2 = "String",
	AirtableValue3 = "DiagnosticWarn",
	AirtableValue4 = "DiagnosticError",
	AirtableValue5 = "Keyword",
	AirtableValue6 = "DiagnosticHint",
	AirtableValue7 = "Constant",
	AirtableEmpty = "Comment",
	AirtableLabel = "Title",
	AirtableBar = "Comment",
	AirtableCue = "Comment",
	AirtablePerson = "Special",
	AirtableMention = "DiagnosticWarn",
	AirtableThread = "Comment",
	AirtableDone = "DiagnosticOk",
	AirtableBorder = "Comment",
	AirtableBorderActive = "Function",
}

---@param name string
---@return table
local function attrs_of(name)
	return vim.api.nvim_get_hl(0, { name = name, link = false })
end

---Defines the plugin's groups, without overriding the user's (`default = true`).
function M.setup_highlights()
	for group, target in pairs(LINKS) do
		vim.api.nvim_set_hl(0, group, { link = target, default = true })
	end
	local title = attrs_of("Title")
	vim.api.nvim_set_hl(0, "AirtableSection", { fg = title.fg, bg = title.bg, bold = true, default = true })
	vim.api.nvim_set_hl(0, "AirtableRule", { fg = attrs_of("Comment").fg, italic = false, default = true })
	local special = attrs_of("Special")
	vim.api.nvim_set_hl(0, "AirtableMe", { fg = special.fg, bg = special.bg, bold = true, default = true })
end

M.setup_highlights()

--- `:colorscheme` clears every group.
vim.api.nvim_create_autocmd("ColorScheme", {
	group = vim.api.nvim_create_augroup("airtable_style", { clear = true }),
	callback = M.setup_highlights,
})

M.ICONS = {
	record = "\239\133\156", --- nf-fa-file_text, U+F15C
	browser = "\239\130\172", --- nf-fa-globe, U+F0AC
	copy = "\239\131\133", --- nf-fa-copy, U+F0C5
	refresh = "\239\128\161", --- nf-fa-refresh, U+F021
	comments = "\239\130\134", --- nf-fa-comments, U+F086
	edit_text = "\243\176\143\171", --- nf-md-pencil, U+F03EB
	edit_select = "\239\133\144", --- nf-fa-caret_square_o_down, U+F150
	link = "\239\130\142", --- nf-fa-external_link, U+F08E
	picker = "\239\131\142", --- nf-fa-table, U+F0CE
	resume = "\239\135\154", --- nf-fa-history, U+F1DA
	split = "\239\131\155", --- nf-fa-columns, U+F0DB
	help = "\239\129\153", --- nf-fa-question_circle, U+F059
	pull_request = "\239\144\135", --- nf-oct-git_pull_request, U+F407
	todo_done = "\226\152\145", --- U+2611
	todo_open = "\226\152\144", --- U+2610
	flag = "\226\154\145", --- U+2691
	fold_closed = "\226\150\184", --- U+25B8
}

---The icon and color a status value has in the pickers: `result_line_prefix` icons and
---`result_line` color rules of any picker. Falls back to the Airtable choice color,
---then to a color picked from the value; no icon in that case.
---@param field string
---@param value string
---@param info AirtableFieldInfo? the field's schema, for the choice color
---@return { icon: string?, color: string }
function M.status(field, value, info)
	local icon, color
	for _, picker in ipairs(require("airtable.config").options.pickers or {}) do
		for _, rule in ipairs(picker.result_line_prefix or {}) do
			local shown, condition = rule[1], rule[2]
			local wanted = condition and condition.value
			if condition and condition.field == field and (wanted == value or (type(wanted) == "table" and vim.tbl_contains(wanted, value))) then
				if type(shown) == "table" then
					icon, color = icon or shown.icon, color or shown.color
				else
					icon = icon or shown
				end
			end
		end
		for _, section in ipairs(picker.result_line or {}) do
			if section.field == field and type(section.hl) == "table" then
				for _, rule in ipairs(section.hl) do
					if rule.value == value then
						color = color or rule.color
					end
				end
			end
		end
	end
	if not color then
		local choice_color
		for _, choice in ipairs(info and info.choices or {}) do
			if choice.name == value then
				choice_color = choice.color
			end
		end
		color = M.value_color(choice_color, value)
	end
	return { icon = icon ~= "" and icon or nil, color = color }
end

---The colors a select choice can have in Airtable (the schema's `choice.color`).
M.CHOICE_COLORS = {
	blueLight2 = "#CFDFFF",
	cyanLight2 = "#D0F0FD",
	tealLight2 = "#C2F5E9",
	greenLight2 = "#D1F7C4",
	yellowLight2 = "#FFEAB6",
	orangeLight2 = "#FEE2D5",
	redLight2 = "#FFDCE5",
	pinkLight2 = "#FFDAF6",
	purpleLight2 = "#EDE2FE",
	grayLight2 = "#EEEEEE",
	blueLight1 = "#9CC7FF",
	cyanLight1 = "#77D1F3",
	tealLight1 = "#72DDC3",
	greenLight1 = "#93E088",
	yellowLight1 = "#FFD66E",
	orangeLight1 = "#FFA981",
	redLight1 = "#FF9EB7",
	pinkLight1 = "#F99DE2",
	purpleLight1 = "#CDB0FF",
	grayLight1 = "#CCCCCC",
	blueBright = "#2D7FF9",
	cyanBright = "#18BFFF",
	tealBright = "#20D9D2",
	greenBright = "#20C933",
	yellowBright = "#FCB400",
	orangeBright = "#FF6F2C",
	redBright = "#F82B60",
	pinkBright = "#FF08C2",
	purpleBright = "#8B46FF",
	grayBright = "#666666",
	blueDark1 = "#2750AE",
	cyanDark1 = "#0B76B7",
	tealDark1 = "#06A09B",
	greenDark1 = "#338A17",
	yellowDark1 = "#B87503",
	orangeDark1 = "#D74D26",
	redDark1 = "#BA1E45",
	pinkDark1 = "#B2158B",
	purpleDark1 = "#6B1CB0",
	grayDark1 = "#444444",
}

---For values without an Airtable color (collaborators, links, plain text).
local FALLBACK_PALETTE = {}
for i = 1, 7 do
	FALLBACK_PALETTE[i] = "AirtableValue" .. i
end

---The same value always gets the same color.
---@param value string
---@return string highlight group
function M.color_for_value(value)
	local hash = 0
	for i = 1, #value do
		hash = (hash * 31 + value:byte(i)) % 2147483647
	end
	return FALLBACK_PALETTE[(hash % #FALLBACK_PALETTE) + 1]
end

---@param choice_color string? Airtable color name
---@param value string
---@return string hex or highlight group
function M.value_color(choice_color, value)
	return M.CHOICE_COLORS[choice_color or ""] or M.color_for_value(value)
end

---@alias AirtableSectionStyle 'pill'|'heading'|'plain'

--- Whole words of the key, a trailing "s" allowed: "Reviewers" is a pill, "Paid" isn't
--- an id.
local PILL_WORDS = { "status", "assignee", "reviewer", "type", "priority", "label", "squad", "application" }
local HEADING_WORDS = { "name", "title", "id" }

---@param words table<string, boolean>
---@param list string[]
local function has_word(words, list)
	for _, word in ipairs(list) do
		if words[word] or words[word .. "s"] then
			return true
		end
	end
	return false
end

---@param key any
---@return table<string, boolean> the lowercase words of a key ("QA Assignee" -> qa, assignee)
local function words_of(key)
	local words = {}
	if type(key) == "string" then
		for word in key:gsub("(%l)(%u)", "%1 %2"):lower():gmatch("%w+") do
			words[word] = true
		end
	end
	return words
end

---Whether the key holds one of the words, as a whole word, a trailing "s" allowed.
---@param key any
---@param list string[]
---@return boolean
function M.key_has(key, list)
	return has_word(words_of(key), list)
end

---@param key any a `buffer.fields` key
---@return AirtableSectionStyle
function M.classify(key)
	if type(key) ~= "string" then
		return "plain"
	end
	local words = words_of(key)
	if has_word(words, PILL_WORDS) then
		return "pill"
	end
	if has_word(words, HEADING_WORDS) then
		return "heading"
	end
	return "plain"
end

return M
