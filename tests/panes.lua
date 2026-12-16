--- Test helpers for the record view's panes (new, beside tests/helpers.lua).
local M = {}

---@param session AirtableSession
---@param field string
---@return AirtablePaneState?
function M.of_field(session, field)
	for _, pane in ipairs(session.panes) do
		for _, region in ipairs(pane.regions) do
			if region.field == field then
				return pane
			end
		end
		for _, key in ipairs(pane.keys) do
			local entry = require("airtable.config").buffer_field_by_key(key)
			if entry and entry.field == field then
				return pane
			end
		end
	end
end

---Puts the cursor in the float of a pane (by id, or the pane of a field).
---@param session AirtableSession
---@param id string
---@return integer buf of the pane
function M.enter(session, id)
	local view = require("airtable.view")
	local pane = view.pane(session, id) or M.of_field(session, id)
	assert(pane, "no pane " .. id)
	local win = view.focus_pane(session, pane.id)
	assert(win, "pane " .. pane.id .. " has no float")
	return pane.buf
end

---Comments and the viewer, for specs that open records without testing comments.
---@param api table airtable.api
---@param list table[]?
---@return fun() restore
function M.stub_comments(api, list)
	return require("tests.helpers").stub(api, {
		list_record_comments = function(_, cb)
			cb(list or {}, nil)
		end,
		whoami = function(cb)
			cb({ id = "usrME", email = "me@example.com" }, nil)
		end,
	})
end

return M
