local config = require("airtable.config")
local honcho = require("honcho")
local style = require("airtable.style")

local M = {}

---One row per picker, as configured, then Resume.
---@return HonchoItem[]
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
		table.insert(items, honcho.separator("more"))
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
	honcho.menu("Airtable", M.items(), { border_color = config.options.menu.border_color })
end

return M
