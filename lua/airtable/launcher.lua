local config = require("airtable.config")
local menu = require("airtable.menu")
local style = require("airtable.style")

local M = {}

---One row per picker, as configured, then Resume.
---@return AirtableMenuItem[]
function M.items()
	local items = {}
	for _, picker in ipairs(config.options.pickers) do
		table.insert(items, {
			icon = picker.icon or style.ICONS.picker,
			label = picker.name,
			color = picker.color or style.MENU.navigate,
			desc = picker.desc or (picker.name == config.options.default_filter and "default" or nil),
			action = function()
				require("airtable").open(picker.name)
			end,
		})
	end
	if #items > 0 then
		table.insert(items, menu.separator("more"))
	end
	table.insert(items, {
		icon = style.ICONS.resume,
		label = "Resume",
		color = style.MENU.muted,
		desc = "last viewed record",
		action = function()
			require("airtable").resume()
		end,
	})
	return items
end

function M.open()
	menu.open("Airtable", M.items())
end

return M
