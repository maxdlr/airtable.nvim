--- Where the user was before a menu or float opened, given back exactly by honcho.focus
--- (window, cursor, mode). Only the picker's own way back is kept here.

local honcho_focus = require("honcho").focus

local M = {}

---@alias AirtableFocus HonchoFocus|{ restore: fun() } A picker gives its own `restore`.

---@return HonchoFocus
function M.capture()
	return honcho_focus.capture()
end

---@param state AirtableFocus?
function M.restore(state)
	if not state then
		return
	end
	if state.restore then
		state.restore()
		return
	end
	honcho_focus.restore(state)
end

return M
