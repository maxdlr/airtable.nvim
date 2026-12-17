--- The record view. One host buffer (`airtable://…`, acwrite: `:w` saves, 'modified'
--- shows unsaved edits) behaves like any buffer for windows, splits, `:e` and `:b`; each
--- window showing it holds a float per pane, anchored to it (airtable.pane_layout says
--- where). The header pane is the title and the save state. Field panes are markdown
--- buffers where `type = "text"` buffer.editable fields are edited in place and
--- autosaved (airtable.autosave); everything else in them is read-only (airtable.regions).

local actions = require("airtable.actions")
local api = require("airtable.api")
local autosave = require("airtable.autosave")
local comments = require("airtable.comments")
local config = require("airtable.config")
local edit = require("airtable.edit")
local focus = require("airtable.focus")
local format = require("airtable.format")
local github = require("airtable.github")
local headers = require("airtable.header")
local notify = require("airtable.notify")
local pane_layout = require("airtable.pane_layout")
local panes = require("airtable.panes")
local regions = require("airtable.regions")
local render = require("airtable.render")
local todo = require("airtable.todo")
local ui = require("airtable.ui")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("airtable_view")
M.SECTION_NS = vim.api.nvim_create_namespace("airtable_sections")
M.PEOPLE_NS = vim.api.nvim_create_namespace("airtable_people")
M.PR_NS = vim.api.nvim_create_namespace("airtable_prs")
M.ZINDEX = 20
M.LOADING_COMMENTS = "Loading comments…"

local GROUP = "airtable_view_windows"

local last_record_id = nil

---@class AirtablePaneState : AirtablePane
---@field buf integer
---@field regions AirtableRegion[]
---@field sections { key: string, mark: integer }[]
---@field static string?
---@field tick integer
---@field line_count integer
---@field rules integer virtual rule lines, for its height
---@field rendering boolean

---@class AirtableView
---@field host_win integer
---@field tab integer
---@field wins table<string, integer> pane id -> float
---@field placed table<string, string> pane id -> last float config, to skip same updates
---@field rects AirtablePaneRect[] the header first, every pane in order
---@field last string? the pane the cursor was in last
---@field saved table<string, any> the host window's options before the view
---@field hosting boolean a command runs in the host window: don't send the cursor to a pane
---@field want string? the pane a move goes to: it opens in full even before it has the cursor
---@field closing boolean

---@type table<integer, AirtableSession> host buf -> session
local sessions = {}
---@type table<integer, { session: AirtableSession, pane: AirtablePaneState }> pane buf -> owner
local owners = {}
---@type table<string, integer> record id -> host buf
local buffers_by_record = {}

---@return string?
function M.last_record_id()
	return last_record_id
end

---The record of a host buffer or of one of its panes' buffers.
---@param buf integer
---@return AirtableSession?
function M.session(buf)
	return sessions[buf] or (owners[buf] and owners[buf].session) or nil
end

---@param buf integer
---@return AirtablePaneState?
function M.pane_of(buf)
	return owners[buf] and owners[buf].pane or nil
end

---@param session AirtableSession
---@param id string
---@return AirtablePaneState?
function M.pane(session, id)
	for _, pane in ipairs(session.panes or {}) do
		if pane.id == id then
			return pane
		end
	end
end

---@param win integer
---@return boolean
local function is_normal(win)
	return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_config(win).relative == ""
end

---@param session AirtableSession
---@return AirtablePaneState?
local function current_pane(session)
	local owner = owners[vim.api.nvim_get_current_buf()]
	return owner and owner.session == session and owner.pane or nil
end

---@param pane AirtablePaneState
---@return integer? row
---@return integer? col
local function current_cursor(pane)
	if vim.api.nvim_get_current_buf() ~= pane.buf then
		return nil
	end
	local pos = vim.api.nvim_win_get_cursor(0)
	return pos[1] - 1, pos[2]
end

---The view a window belongs to, as its host or as one of its floats.
---@param win integer
---@return AirtableSession? session
---@return AirtableView? view
---@return string? id the pane, when the window is one of its floats
local function view_of_win(win)
	for _, session in pairs(sessions) do
		for host, view in pairs(session.views) do
			if host == win then
				return session, view, nil
			end
			for id, float in pairs(view.wins) do
				if float == win then
					return session, view, id
				end
			end
		end
	end
end

local on_change
local schedule_sync
local sync

--- Only allow changes while the cursor is inside an editable region of the pane.
---@param session AirtableSession
---@param pane AirtablePaneState
local function update_gate(session, pane)
	if session.closed or pane.rendering or pane.kind == "comments" then
		return
	end
	--- A change can reach us before its TextChanged (InsertEnter right after `o` added
	--- a line): process it first, so the regions are where the cursor expects them.
	if vim.api.nvim_buf_get_changedtick(pane.buf) ~= pane.tick then
		on_change(session, pane)
	end
	local row, col = current_cursor(pane)
	if not row then
		return
	end
	local inside = regions.at(pane.buf, pane.regions, row, col) ~= nil
	if vim.bo[pane.buf].modifiable ~= inside then
		vim.bo[pane.buf].modifiable = inside
	end
end

---@param session AirtableSession
local function update_name(session)
	local name_field = config.options.buffer.name and config.options.buffer.name.field
	local identifier = name_field and format.field(session.record.fields[name_field]) or ""
	if identifier == "" then
		identifier = session.record_id
	end
	local name = "Airtable  airtable://" .. identifier:gsub("\n", " ")
	if vim.api.nvim_buf_get_name(session.buf) ~= name then
		--- Another record (or a stale buffer) may already hold that name.
		if not pcall(vim.api.nvim_buf_set_name, session.buf, name) then
			name = string.format("%s [%s]", name, session.record_id)
			pcall(vim.api.nvim_buf_set_name, session.buf, name)
		end
	end
	name = vim.api.nvim_buf_get_name(session.buf)
	for _, pane in ipairs(session.panes) do
		if pane.kind ~= "comments" then
			local pane_name = name .. "#" .. pane.id
			if vim.api.nvim_buf_get_name(pane.buf) ~= pane_name then
				pcall(vim.api.nvim_buf_set_name, pane.buf, pane_name)
			end
		end
	end
end

---@param session AirtableSession
local function collect_regions(session)
	local all = {}
	for _, pane in ipairs(session.panes) do
		vim.list_extend(all, pane.regions)
	end
	session.regions = all
end

---@param session AirtableSession
---@param pane AirtablePaneState
---@param record AirtableRecord
---@param values table<string, string>
---@return AirtableLayout
local function pane_layout_of(session, pane, record, values)
	local opts = { editable = true, schema = session.schema, values = values }
	if pane.kind == "header" then
		opts.width = pane.width or vim.o.columns
		opts.viewer = session.viewer
		return (headers.layout(record, opts))
	end
	opts.title = false
	opts.keys = {}
	for _, key in ipairs(pane.keys) do
		opts.keys[key] = true
	end
	opts.rows = true
	opts.labelled = #pane.keys > 1
	local layout = render.layout(record, opts)
	local empty = #layout.lines == 0
	layout = render.trim(layout)
	layout.empty = empty
	return layout
end


---@param buf integer
---@param lines string[]
---@param keep_undo boolean?
local function replace_lines(buf, lines, keep_undo)
	if keep_undo then
		vim.api.nvim_buf_call(buf, function()
			pcall(vim.cmd, "undojoin")
		end)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		return
	end
	--- Documented way to clear the undo history (:h clear-undo).
	local undolevels = vim.api.nvim_get_option_value("undolevels", { buf = buf })
	vim.api.nvim_set_option_value("undolevels", -1, { buf = buf })
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.api.nvim_set_option_value("undolevels", undolevels, { buf = buf })
end

---@param session AirtableSession
---@param pane AirtablePaneState
local function render_comments(session, pane)
	local lines, marks, spans =
		{ M.LOADING_COMMENTS }, { { line = 0, col = 0, opts = { hl_group = "Comment", end_col = #M.LOADING_COMMENTS } } }, {}
	pane.meta, pane.meta_folded = nil, nil
	if session.comments and #session.comments > 0 then
		lines, marks, spans = comments.layout(session.comments, session.viewer, { folded = session.comment_folds })
		local stats = comments.stats(session.comments, session.viewer)
		pane.meta = tostring(stats.total) .. (stats.mentions > 0 and (" · @ " .. stats.mentions) or "")
		pane.meta_folded = stats.last and ("last " .. stats.last.author .. " " .. stats.last.age) or nil
	end
	pane.spans = spans
	vim.bo[pane.buf].modifiable = true
	replace_lines(pane.buf, lines)
	vim.bo[pane.buf].modifiable = false
	vim.bo[pane.buf].modified = false
	vim.api.nvim_buf_clear_namespace(pane.buf, M.NAMESPACE, 0, -1)
	render.apply_extmarks(pane.buf, M.NAMESPACE, marks)
	pane.rules, pane.line_count = 0, #lines
end

---The comment under the cursor of the comments pane.
---@param session AirtableSession
---@return table? comment
---@return { id: string, first: integer, last: integer, folded: boolean }? span
function M.comment_at_cursor(session)
	local pane = current_pane(session)
	local row = pane and pane.kind == "comments" and current_cursor(pane)
	if not row then
		return nil
	end
	for _, span in ipairs(pane.spans or {}) do
		if row >= span.first and row <= span.last then
			for _, comment in ipairs(session.comments or {}) do
				if comment.id == span.id then
					return comment, span
				end
			end
		end
	end
end

---The right end of the header's title row: how many panes the window left out, and when
---the record was updated.
---@param session AirtableSession
---@param record AirtableRecord? default: the session's
function M.draw_header_right(session, record)
	local pane = M.pane(session, "header")
	if not pane or not vim.api.nvim_buf_is_valid(pane.buf) then
		return
	end
	local hidden = 0
	for _, view in pairs(session.views) do
		hidden = math.max(hidden, view.hidden or 0)
	end
	local parts = {}
	if hidden > 0 then
		table.insert(parts, string.format("+%d hidden", hidden))
	end
	local updated = render.updated_text(record or session.record, session.schema or {})
	if updated then
		table.insert(parts, updated)
	end
	if #parts == 0 then
		if pane.right_mark then
			pcall(vim.api.nvim_buf_del_extmark, pane.buf, M.NAMESPACE, pane.right_mark)
			pane.right_mark = nil
		end
		return
	end
	pane.right_mark = vim.api.nvim_buf_set_extmark(pane.buf, M.NAMESPACE, 0, 0, {
		id = pane.right_mark,
		virt_text = { { table.concat(parts, " · "), "Comment" } },
		virt_text_pos = "right_align",
	})
end

---Colours the `@name`s of a pane: the viewer's in bold. The marks follow the text.
---@param session AirtableSession
---@param pane AirtablePaneState
local function paint_people(session, pane)
	for _, person in ipairs(pane.people or {}) do
		local hl = headers.is_viewer(person, session.viewer) and "AirtableMe" or "AirtablePerson"
		local row, col, end_row, end_col = person.line, person.col, person.line, person.end_col
		if person.mark then
			local pos = vim.api.nvim_buf_get_extmark_by_id(pane.buf, M.PEOPLE_NS, person.mark, { details = true })
			if pos[1] then
				row, col, end_row, end_col = pos[1], pos[2], pos[3].end_row, pos[3].end_col
			end
		end
		person.mark = vim.api.nvim_buf_set_extmark(pane.buf, M.PEOPLE_NS, row, col, {
			id = person.mark,
			end_row = end_row,
			end_col = end_col,
			hl_group = hl,
			priority = 200,
		})
	end
end

---@param session AirtableSession
---@param pane AirtablePaneState
---@param record AirtableRecord
---@param values table<string, string>
---@param keep_undo boolean?
local function render_pane(session, pane, record, values, keep_undo)
	if pane.kind == "comments" then
		return render_comments(session, pane)
	end
	local buf = pane.buf
	local layout = pane_layout_of(session, pane, record, values)
	pane.empty = layout.empty == true
	pane.people = layout.people or {}
	if layout.has_people or #pane.people > 0 then
		session.wants_viewer = true
	end
	local row, col = current_cursor(pane)

	pane.rendering = true
	vim.bo[buf].modifiable = true
	vim.bo[buf].readonly = false
	replace_lines(buf, layout.lines, keep_undo)

	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	vim.api.nvim_buf_clear_namespace(buf, M.SECTION_NS, 0, -1)
	vim.api.nvim_buf_clear_namespace(buf, M.PEOPLE_NS, 0, -1)
	render.apply_extmarks(buf, M.NAMESPACE, layout.extmarks)
	paint_people(session, pane)
	pane.rules = 0
	for _, mark in ipairs(layout.extmarks) do
		if mark.opts.virt_lines then
			pane.rules = pane.rules + 1
		end
	end
	if pane.kind == "header" then
		pane.right_mark = nil
		M.draw_header_right(session, record)
	end
	pane.sections = {}
	for _, section in ipairs(layout.sections) do
		local mark = vim.api.nvim_buf_set_extmark(buf, M.SECTION_NS, section.row, 0, { right_gravity = false })
		table.insert(pane.sections, { key = section.key, mark = mark })
	end
	pane.regions = regions.attach(buf, layout.regions)
	for _, region in ipairs(pane.regions) do
		region.buf = buf
	end
	pane.static = regions.static_text(buf, pane.regions)
	regions.decorate(buf, pane.regions)
	if pane.kind == "fields" then
		pane.meta = todo.decorate(buf)
	end

	if row then
		row = math.min(row, vim.api.nvim_buf_line_count(buf) - 1)
		local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
		pcall(vim.api.nvim_win_set_cursor, 0, { row + 1, math.min(col, #line) })
	end
	pane.tick = vim.api.nvim_buf_get_changedtick(buf)
	pane.line_count = vim.api.nvim_buf_line_count(buf)
	pane.rendering = false
	update_gate(session, pane)
end

---@param session AirtableSession
---@param record AirtableRecord
---@param opts { values: table<string, string>?, preserve_dirty: boolean?, keep_baseline: boolean? }?
---  values: buffer text per field, overriding the record's values.
---  preserve_dirty: keep the text of fields with unsaved edits instead of the record's.
---  keep_baseline: don't reset baselines from `record` (it isn't newer data).
local function render_into(session, record, opts)
	opts = opts or {}
	local values = opts.values or {}
	if opts.preserve_dirty then
		for _, region in ipairs(session.regions) do
			local text = regions.text(region.buf, region)
			if text ~= session.baseline[region.field] then
				values[region.field] = text
			end
		end
	end
	for _, pane in ipairs(session.panes) do
		render_pane(session, pane, record, values)
	end
	collect_regions(session)
	if not opts.keep_baseline then
		session.baseline = {}
		for _, region in ipairs(session.regions) do
			session.baseline[region.field] = region.baseline
		end
	end
	session.record = record
	autosave.refresh_status(session)
	M.decorate_prs(session)
	schedule_sync()
end

--- Something outside the pane's editable regions changed (or a single-line field gained
--- a line break): rebuild the pane's static parts around its regions' current text. The
--- user's edits inside regions survive; the stray change is dropped.
---@param session AirtableSession
---@param pane AirtablePaneState
local function restore(session, pane)
	if session.closed or not vim.api.nvim_buf_is_valid(pane.buf) then
		return
	end
	local values = regions.values(pane.buf, pane.regions)
	render_pane(session, pane, session.record, values, true)
	collect_regions(session)
	notify.notify("Read-only", "only field values can be edited, change reverted", vim.log.levels.WARN)
	autosave.changed(session)
	schedule_sync()
end

---@param pane AirtablePaneState
local function violates_structure(pane)
	if regions.static_text(pane.buf, pane.regions) ~= pane.static then
		return true
	end
	for _, region in ipairs(pane.regions) do
		if region.single_line then
			local sr, _, er = regions.range(pane.buf, region)
			if er > sr then
				return true
			end
		end
	end
	return false
end

--- Some legitimate edits leave the region extmarks slightly off (see regions.normalize
--- and regions.absorb). Tries each fix in turn and keeps the first one that makes the
--- static text match again; nothing is changed if none does.
---@param pane AirtablePaneState
---@param added integer Lines added since the last good state
---@return boolean repaired
local function repair(pane, added)
	local buf, regs = pane.buf, pane.regions
	local snapshot = regions.snapshot(buf, regs)
	local attempts = {
		function()
			regions.normalize(buf, regs)
		end,
		function()
			regions.absorb(buf, regs, pane.static, added)
		end,
	}
	for _, attempt in ipairs(attempts) do
		attempt()
		if not violates_structure(pane) then
			return true
		end
		regions.restore_ranges(buf, regs, snapshot)
	end
	return false
end

---@param session AirtableSession
---@param pane AirtablePaneState
function on_change(session, pane)
	if pane.rendering or session.closed or pane.kind == "comments" then
		return
	end
	local tick = vim.api.nvim_buf_get_changedtick(pane.buf)
	if tick == pane.tick then
		return
	end
	pane.tick = tick
	local line_count = vim.api.nvim_buf_line_count(pane.buf)
	if violates_structure(pane) and not repair(pane, line_count - pane.line_count) then
		vim.schedule(function()
			restore(session, pane)
		end)
		return
	end
	local grew = line_count ~= pane.line_count
	pane.line_count = line_count
	regions.decorate(pane.buf, pane.regions)
	local meta = pane.kind == "fields" and todo.decorate(pane.buf) or pane.meta
	autosave.changed(session)
	if grew or meta ~= pane.meta then
		pane.meta = meta
		schedule_sync()
	end
end

---@param session AirtableSession
---@param row integer? 0-based, default: the cursor's
---@return string? key of the section holding the row, in the pane of the cursor
function M.section_key_at(session, row)
	local pane = current_pane(session)
	if not pane then
		return nil
	end
	row = row or current_cursor(pane)
	if not row then
		return nil
	end
	local found
	for _, section in ipairs(pane.sections or {}) do
		local pos = vim.api.nvim_buf_get_extmark_by_id(pane.buf, M.SECTION_NS, section.mark, {})
		if pos[1] and pos[1] <= row then
			found = section.key
		end
	end
	return found
end

---@param session AirtableSession
---@return AirtableBufferField? the `buffer.fields` entry whose section is under the cursor
function M.field_at_cursor(session)
	local found = M.section_key_at(session)
	return found and config.buffer_field_by_key(found) or nil
end

---@param session AirtableSession
---@return AirtableView?
local function current_view(session)
	local _, view = view_of_win(vim.api.nvim_get_current_win())
	if view and session.views[view.host_win] == view then
		return view
	end
	local tab = vim.api.nvim_get_current_tabpage()
	for _, candidate in pairs(session.views) do
		if candidate.tab == tab then
			return candidate
		end
	end
end

local render_view

---Puts the cursor in a pane of the view, laying the view out again when the pane was
---left out for lack of room.
---@param session AirtableSession
---@param view AirtableView
---@param id string
---@return integer? win
local function focus_pane(session, view, id)
	if session.zoomed and session.zoomed ~= id then
		session.zoomed = nil
	end
	local win = view.wins[id]
	if not (win and vim.api.nvim_win_is_valid(win)) then
		--- The layout may close the float of the cursor: Neovim then enters the host,
		--- which must not send the cursor back to its last pane.
		view.want, view.hosting = id, true
		render_view(session, view)
		view.want, view.hosting = nil, false
		win = view.wins[id]
	end
	if win and vim.api.nvim_win_is_valid(win) then
		vim.api.nvim_set_current_win(win)
		return win
	end
end

---@param session AirtableSession
---@return string id of the pane the cursor goes to first
local function first_pane(session)
	for _, pane in ipairs(session.panes) do
		if pane.kind == "fields" and not pane.empty then
			return pane.id
		end
	end
	return "header"
end

---@param session AirtableSession
---@param view AirtableView
local function focus_view(session, view)
	focus_pane(session, view, view.last or session.last_pane or first_pane(session))
end

--- Moves the cursor to the end of a field's region and starts insert mode there.
---@param session AirtableSession
---@param field string
function M.focus_field(session, field)
	for _, region in ipairs(session.regions) do
		if region.field == field then
			vim.schedule(function()
				if session.closed then
					return
				end
				local owner = owners[region.buf]
				local view = current_view(session)
				if not (owner and view and focus_pane(session, view, owner.pane.id)) then
					return
				end
				local _, _, er, ec = regions.range(region.buf, region)
				vim.api.nvim_win_set_cursor(0, { er + 1, ec })
				update_gate(session, owner.pane)
				vim.cmd("startinsert!")
			end)
			return
		end
	end
	notify.notify("Not Editable", string.format('"%s" can\'t be edited in the buffer', field), vim.log.levels.INFO)
end

---@param session AirtableSession
---@param field string
---@return boolean
local function has_region(session, field)
	for _, region in ipairs(session.regions) do
		if region.field == field then
			return true
		end
	end
	return false
end

---Text fields shown in a pane are edited in it; the others, and select fields, from a
---float, then the view shows the new value (unsaved text edits are saved first and kept).
---@param session AirtableSession
---@param entry AirtableEditableField
---@param origin AirtableFocus? where the cursor goes back to when the float is gone
function M.edit(session, entry, origin)
	if entry.type == "text" and has_region(session, entry.field) then
		M.focus_field(session, entry.field)
		return
	end
	local function on_updated(updated_record)
		if session.closed then
			return
		end
		local latest = autosave.settle(session) or updated_record
		render_into(session, latest, { preserve_dirty = true })
		update_name(session)
	end
	if entry.type == "select" then
		edit.select(session.record, entry.field, on_updated, function()
			focus.restore(origin)
		end)
	else
		edit.text(session.record, entry.field, on_updated, origin)
	end
end

---Draws the header again, now that who the viewer is is known (their name in bold).
---@param session AirtableSession
local function refresh_header(session)
	local pane = M.pane(session, "header")
	if pane and not session.closed and vim.api.nvim_buf_is_valid(pane.buf) then
		render_pane(session, pane, session.record, regions.values(pane.buf, pane.regions), true)
		collect_regions(session)
		schedule_sync()
	end
end

---@param session AirtableSession
local function load_comments(session)
	session.comments = nil
	session.comments_wait = (session.comments_wait or 0) + 1
	local wait = session.comments_wait
	local function done(list)
		if session.closed or session.comments_wait ~= wait then
			return
		end
		session.comments = list
		local pane = M.pane(session, "comments")
		if pane then
			render_comments(session, pane)
		end
		schedule_sync()
	end
	api.list_record_comments(session.record_id, function(list, err)
		if err then
			notify.error(err)
			return done({})
		end
		if #list == 0 and not session.wants_viewer then
			return done(list)
		end
		api.whoami(function(viewer)
			if session.closed then
				return
			end
			session.viewer = viewer
			done(list)
			if session.wants_viewer and viewer then
				refresh_header(session)
				for _, pane in ipairs(session.panes) do
					if pane.kind == "fields" and vim.api.nvim_buf_is_valid(pane.buf) then
						paint_people(session, pane)
					end
				end
			end
		end)
	end)
end

---@param session AirtableSession
function M.refresh(session)
	autosave.settle(session)
	github.reset()
	notify.loading("reloading the record…")
	api.get_record(session.record_id, function(record, err)
		if err then
			notify.error(err)
			return
		end
		if session.closed then
			return
		end
		render_into(session, record, { preserve_dirty = true })
		autosave.reset_status(session)
		update_name(session)
		load_comments(session)
		notify.notify("Refreshed", "record reloaded from Airtable", vim.log.levels.INFO, { id = notify.LOADING_ID })
	end)
end

---@param session AirtableSession
---@param pane AirtablePaneState
local function region_at_cursor(session, pane)
	local row, col = current_cursor(pane)
	if not row then
		return nil
	end
	return regions.at(pane.buf, pane.regions, row, col), row, col
end

---Runs `fn` from the host window, so window commands act on it and not on a float.
---@param view AirtableView
---@param fn fun()
local function in_host(view, fn)
	if not vim.api.nvim_win_is_valid(view.host_win) then
		return
	end
	view.hosting = true
	vim.api.nvim_set_current_win(view.host_win)
	local ok, err = pcall(fn)
	view.hosting = false
	if not ok then
		notify.notify("Error", tostring(err), vim.log.levels.ERROR)
	end
end

---The window command of smart-splits when installed, else the native one.
---@param direction 'h'|'j'|'k'|'l'
local function window_move(direction)
	local names = { h = "left", j = "down", k = "up", l = "right" }
	local ok, splits = pcall(require, "smart-splits")
	local go = ok and type(splits) == "table" and splits["move_cursor_" .. names[direction]]
	if go then
		return go()
	end
	vim.cmd.wincmd(direction)
end

---To the pane beside the cursor's; past the edge of the view, to the window beside it.
---@param direction 'h'|'j'|'k'|'l'
function M.move(direction)
	local session, view, id = view_of_win(vim.api.nvim_get_current_win())
	if not (session and view and id) then
		return
	end
	local target = pane_layout.neighbor(view.rects, id, direction)
	if target then
		focus_pane(session, view, target)
		return
	end
	local origin = vim.api.nvim_get_current_win()
	view.hosting = true
	vim.api.nvim_set_current_win(view.host_win)
	local ok = pcall(window_move, direction)
	view.hosting = false
	if not ok or vim.api.nvim_get_current_win() == view.host_win then
		if vim.api.nvim_win_is_valid(origin) then
			vim.api.nvim_set_current_win(origin)
		end
	end
end

---@param session AirtableSession
---@param pane AirtablePaneState
local function set_keymaps(session, pane)
	local buf = pane.buf
	local function map(mode, lhs, rhs, desc, expr)
		vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc, expr = expr, nowait = true })
	end

	map("n", "<CR>", function()
		actions.open_buffer_menu(session)
	end, "Airtable record actions")

	map("n", "go", function()
		local url = ui.url_under_cursor()
		if not url then
			notify.notify("No URL", "no URL under cursor", vim.log.levels.INFO)
			return
		end
		vim.ui.open(url)
	end, "Open URL under cursor")

	if github.available() then
		map("n", "K", function()
			return github.hover_at_cursor() and "" or "K"
		end, "Show the linked GitHub PR / keyword lookup", true)

		map("n", "gb", function()
			local repo, number = github.ref_at_cursor(ui.url_under_cursor())
			if not repo then
				notify.notify("No PR", "no GitHub PR link under cursor", vim.log.levels.INFO)
				return
			end
			github.open(repo, number)
		end, "Open the linked GitHub PR in a buffer")
	end

	map("n", "za", function()
		M.toggle_fold(session)
	end, "Fold or unfold the pane")

	map("n", "=", function()
		M.raise(session)
	end, "Open the pane, then show it alone")
	map("n", "-", function()
		M.lower(session)
	end, "Show the other panes again, then fold the pane")

	map("n", "q", function()
		M.quit(session)
	end, "Save and close the record")

	map("n", "?", function()
		actions.open_help(session, focus.capture())
	end, "Airtable help")

	for _, direction in ipairs({ "h", "j", "k", "l" }) do
		map("n", "<C-" .. direction .. ">", function()
			M.move(direction)
		end, "Go to the pane or window " .. ({ h = "left", j = "below", k = "above", l = "right" })[direction])
	end

	require("airtable.keys").apply(session, buf)

	if pane.kind == "comments" then
		return
	end
	--- Single-line fields can't gain a line.
	local function guard_single_line(key)
		return function()
			local region = region_at_cursor(session, pane)
			if region and region.single_line then
				return ""
			end
			return key
		end
	end
	--- An empty value ends its row: a normal-mode cursor stops before it, outside the
	--- field, where Neovim refuses `i`, `a` and `A` (the buffer is not modifiable there).
	local function insert_into_empty(key)
		return function()
			local row = current_cursor(pane)
			local line = row and vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
			for _, region in ipairs(pane.regions) do
				local sr, sc, er, ec = regions.range(buf, region)
				if line and sr == row and er == row and sc == ec and ec >= #line then
					vim.bo[buf].modifiable = true
					return "A"
				end
			end
			return key
		end
	end
	for _, key in ipairs({ "i", "a", "A" }) do
		map("n", key, insert_into_empty(key), "Insert", true)
	end
	map("n", "o", guard_single_line("o"), "Open line below", true)
	map("n", "O", guard_single_line("O"), "Open line above", true)
	map("i", "<CR>", guard_single_line("<CR>"), "New line", true)

	--- Don't join a field with the read-only text around it.
	map("i", "<BS>", function()
		local region, row, col = region_at_cursor(session, pane)
		if region and regions.is_at_start(buf, region, row, col) then
			return ""
		end
		return "<BS>"
	end, "Backspace", true)
	map("i", "<Del>", function()
		local region, row, col = region_at_cursor(session, pane)
		if region and regions.is_at_end(buf, region, row, col) then
			return ""
		end
		return "<Del>"
	end, "Delete", true)
end

---@param win integer
---@param opts table<string, any>
local function window_options(win, opts)
	for name, value in pairs(opts) do
		vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
	end
end

local HOST_OPTIONS = {
	number = false,
	relativenumber = false,
	signcolumn = "no",
	foldcolumn = "0",
	cursorline = false,
	list = false,
	statuscolumn = "",
	fillchars = "eob: ",
}

---@param view AirtableView
---@param id string
local function remove_float(view, id)
	local win = view.wins[id]
	view.wins[id], view.placed[id] = nil, nil
	if win and vim.api.nvim_win_is_valid(win) then
		pcall(vim.api.nvim_win_close, win, true)
	end
end

---@param session AirtableSession
---@param view AirtableView
local function destroy_view(session, view)
	view.closing = true
	if session.views[view.host_win] == view then
		session.views[view.host_win] = nil
	end
	for _, id in ipairs(vim.tbl_keys(view.wins)) do
		remove_float(view, id)
	end
	if vim.api.nvim_win_is_valid(view.host_win) then
		for name, value in pairs(view.saved) do
			pcall(vim.api.nvim_set_option_value, name, value, { scope = "local", win = view.host_win })
		end
	end
end

---@param pane AirtablePaneState
---@param width integer outer width of its float
---@return integer screen rows of its text
local function measure(pane, width)
	local inner = math.max(1, width - pane_layout.BORDER)
	local rows = pane.rules or 0
	for _, line in ipairs(vim.api.nvim_buf_get_lines(pane.buf, 0, -1, false)) do
		--- Every row of an editable section starts with its 2-cell inline border.
		rows = rows + pane_layout.wrapped_rows(line, inner - 2)
	end
	return rows
end

---@param session AirtableSession
---@param view AirtableView
---@param pane AirtablePaneState
---@param rect AirtablePaneRect
local function place(session, view, pane, rect)
	local header = pane.kind == "header"
	local cfg = {
		relative = "win",
		win = view.host_win,
		row = rect.row,
		col = rect.col,
		width = math.max(1, rect.width - (header and 0 or pane_layout.BORDER)),
		height = math.max(1, rect.height),
		zindex = M.ZINDEX,
		border = header and "none" or "rounded",
	}
	if not header then
		local folded = session.folded[pane.id]
		local meta = (pane.meta and ("  " .. pane.meta) or "") .. (folded and pane.meta_folded and ("  " .. pane.meta_folded) or "")
		cfg.title = { { " " .. (folded and "▸ " or "") .. pane.title .. meta .. " ", "FloatTitle" } }
		cfg.title_pos = "left"
		cfg.footer = rect.hidden > 0 and { { string.format(" +%d lines ", rect.hidden), "Comment" } } or ""
		cfg.footer_pos = "right"
	end
	local key = vim.inspect(cfg)
	local win = view.wins[pane.id]
	local border_hl = ("NormalFloat:Normal,FloatBorder:%s"):format(view.active == pane.id and "AirtableBorderActive" or "AirtableBorder")
	if win and vim.api.nvim_win_is_valid(win) then
		if view.placed[pane.id] ~= key then
			vim.api.nvim_win_set_config(win, cfg)
		end
		if not header and vim.wo[win].winhighlight ~= border_hl then
			vim.wo[win].winhighlight = border_hl
		end
	else
		win = vim.api.nvim_open_win(
			pane.buf,
			false,
			vim.tbl_extend("force", cfg, { style = "minimal", focusable = false, mouse = true })
		)
		window_options(win, {
			--- The header's rule is wider than the window and its title is one row.
			wrap = not header,
			linebreak = true,
			cursorline = false,
			foldenable = false,
			--- Tasks are drawn as ☐ and ☑ (airtable.todo), shown as typed in Insert mode.
			conceallevel = 2,
			concealcursor = "nc",
			winhighlight = header and "NormalFloat:Normal" or border_hl,
		})
		view.wins[pane.id] = win
	end
	view.placed[pane.id] = key
end

---Lays the panes out in the host window and makes the floats match.
---@param session AirtableSession
---@param view AirtableView
function render_view(session, view)
	if view.closing or session.closed or not vim.api.nvim_win_is_valid(view.host_win) then
		return
	end
	local width = vim.api.nvim_win_get_width(view.host_win)
	local height = vim.api.nvim_win_get_height(view.host_win)
	local _, current_view_of, current = view_of_win(vim.api.nvim_get_current_win())
	local focused = view.want or (current_view_of == view and current) or view.last

	local body = {}
	for _, pane in ipairs(session.panes) do
		local shown = (pane.kind == "fields" and not pane.empty)
			or (pane.kind == "comments" and not (session.comments and #session.comments == 0))
		if shown then
			table.insert(body, pane)
		end
	end
	local function slots(widths)
		return vim.tbl_map(function(pane)
			return {
				id = pane.id,
				wanted = widths and measure(pane, widths[pane.id]) or pane.line_count,
				long = pane.long,
				folded = session.folded[pane.id] == true,
			}
		end, body)
	end
	local header = M.pane(session, "header")
	if header and header.width ~= width then
		header.width = width
		render_pane(session, header, session.record, regions.values(header.buf, header.regions), true)
		collect_regions(session)
	end
	local header_height = header and header.line_count or pane_layout.HEADER
	local zoom = session.zoomed
	if zoom and not vim.iter(body):any(function(pane)
		return pane.id == zoom
	end) then
		zoom, session.zoomed = nil, nil
	end
	local opts = {
		focus = focused,
		stack_below = config.options.buffer.stack_below,
		wide_from = config.options.buffer.wide_from,
		header = header_height,
		zoom = zoom,
	}
	local rects = pane_layout.compute(width, height, slots(), opts)
	local widths = {}
	for _, rect in ipairs(rects) do
		widths[rect.id] = rect.width
	end
	rects = pane_layout.compute(width, height, slots(widths), opts)

	local header_rect = { id = "header", row = 0, col = 0, width = width, height = header_height, hidden = 0, unit = 0 }
	view.rects = { header_rect }
	vim.list_extend(view.rects, rects)
	view.active = current_view_of == view and current or nil

	local dropped = 0
	for _, rect in ipairs(rects) do
		dropped = dropped + (rect.height == 0 and 1 or 0)
	end
	if view.hidden ~= dropped then
		view.hidden = dropped
		M.draw_header_right(session)
	end

	local keep = { header = true }
	if header then
		place(session, view, header, header_rect)
	end
	for _, rect in ipairs(rects) do
		local pane = M.pane(session, rect.id)
		if pane and rect.height > 0 then
			keep[rect.id] = true
			place(session, view, pane, rect)
		end
	end
	for _, id in ipairs(vim.tbl_keys(view.wins)) do
		if not keep[id] then
			remove_float(view, id)
		end
	end
	local narrow = width < M.NARROW
	if view.narrow ~= narrow then
		view.narrow = narrow
		M.decorate_prs(session)
	end
end

---@param session AirtableSession
---@param win integer a normal window showing the host buffer
---@return AirtableView
local function create_view(session, win)
	local view = {
		host_win = win,
		tab = vim.api.nvim_win_get_tabpage(win),
		wins = {},
		placed = {},
		rects = {},
		saved = {},
		hosting = false,
		closing = false,
	}
	for name in pairs(HOST_OPTIONS) do
		view.saved[name] = vim.api.nvim_get_option_value(name, { scope = "local", win = win })
	end
	window_options(win, HOST_OPTIONS)
	session.views[win] = view
	render_view(session, view)
	return view
end

---A float that came to show another buffer (`:e`, a picker) gets its pane back, and
---the host window shows what was opened.
---@param view AirtableView
---@param pane AirtablePaneState
---@param win integer
local function reclaim(view, pane, win)
	local foreign = vim.api.nvim_win_get_buf(win)
	local cursor = vim.api.nvim_win_get_cursor(win)
	local was_current = vim.api.nvim_get_current_win() == win
	vim.api.nvim_win_set_buf(win, pane.buf)
	if vim.api.nvim_win_is_valid(view.host_win) then
		view.hosting = true
		vim.api.nvim_win_set_buf(view.host_win, foreign)
		pcall(vim.api.nvim_win_set_cursor, view.host_win, cursor)
		if was_current then
			vim.api.nvim_set_current_win(view.host_win)
		end
		view.hosting = false
	end
end

---Makes the floats match the windows: a view for each normal window of the tab that
---shows a record, none for a window that shows something else, and no pane buffer in a
---normal window (a split made from a float shows the record).
function sync()
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local owner = is_normal(win) and owners[vim.api.nvim_win_get_buf(win)]
		if owner and not owner.session.closed then
			vim.api.nvim_win_set_buf(win, owner.session.buf)
		end
	end
	for _, session in pairs(sessions) do
		for _, view in pairs(session.views) do
			for id, win in pairs(view.wins) do
				local pane = M.pane(session, id)
				if pane and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) ~= pane.buf then
					reclaim(view, pane, win)
				end
			end
		end
	end
	for _, session in pairs(sessions) do
		for host, view in pairs(session.views) do
			if
				not vim.api.nvim_win_is_valid(host)
				or vim.api.nvim_win_get_buf(host) ~= session.buf
				or vim.api.nvim_win_get_tabpage(host) ~= view.tab
			then
				destroy_view(session, view)
			end
		end
	end
	local current, tab = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_tabpage()
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
		local session = is_normal(win) and sessions[vim.api.nvim_win_get_buf(win)]
		if session and not session.closed and not session.views[win] then
			local view = create_view(session, win)
			if win == current then
				focus_view(session, view)
			end
		end
	end
	for _, session in pairs(sessions) do
		for _, view in pairs(session.views) do
			if view.tab == tab then
				render_view(session, view)
			end
		end
	end
end

local sync_waits = false

function schedule_sync()
	if sync_waits then
		return
	end
	sync_waits = true
	vim.schedule(function()
		sync_waits = false
		sync()
	end)
end

---@param session AirtableSession
local function close_session(session)
	if session.closed then
		return
	end
	autosave.settle(session)
	autosave.close(session)
	for _, view in pairs(session.views) do
		destroy_view(session, view)
	end
	sessions[session.buf] = nil
	if buffers_by_record[session.record_id] == session.buf then
		buffers_by_record[session.record_id] = nil
	end
	pcall(vim.api.nvim_del_augroup_by_name, "airtable_buffer_" .. session.buf)
	for _, pane in ipairs(session.panes) do
		owners[pane.buf] = nil
		if vim.api.nvim_buf_is_valid(pane.buf) then
			pcall(vim.api.nvim_buf_delete, pane.buf, { force = true })
		end
	end
end

---@param session AirtableSession
---@param buf integer
---@return boolean
local function owns(session, buf)
	return buf == session.buf or (owners[buf] ~= nil and owners[buf].session == session)
end

---@param session AirtableSession
local function set_autocmds(session)
	local group = vim.api.nvim_create_augroup("airtable_buffer_" .. session.buf, { clear = true })
	local function on(events, buf, fn)
		vim.api.nvim_create_autocmd(events, { group = group, buffer = buf, callback = fn })
	end
	local function flush_when_gone()
		--- Deferred a tick: moving to another pane of the record is not leaving it, and
		--- when the buffer is being deleted, BufUnload saves right after.
		vim.schedule(function()
			if not session.closed and not owns(session, vim.api.nvim_get_current_buf()) and autosave.is_dirty(session) then
				autosave.flush(session)
			end
		end)
	end

	on("BufWriteCmd", session.buf, function()
		autosave.flush(session)
	end)
	on({ "BufLeave", "BufHidden" }, session.buf, flush_when_gone)
	on({ "BufUnload", "BufWipeout" }, session.buf, function()
		close_session(session)
	end)

	for _, pane in ipairs(session.panes) do
		local buf = pane.buf
		on({ "TextChanged", "TextChangedI", "TextChangedP" }, buf, function()
			on_change(session, pane)
		end)
		on({ "CursorMoved", "CursorMovedI", "BufEnter", "InsertEnter" }, buf, function()
			update_gate(session, pane)
		end)
		on("BufWriteCmd", buf, function()
			autosave.flush(session)
		end)
		--- Scheduled: the mode may still read as insert inside InsertLeave.
		on("InsertLeave", buf, function()
			vim.schedule(function()
				if not session.closed and autosave.is_dirty(session) then
					autosave.changed(session)
				end
			end)
		end)
		on("BufLeave", buf, flush_when_gone)
		on({ "BufUnload", "BufWipeout" }, buf, function()
			if not session.closed then
				vim.schedule(function()
					if vim.api.nvim_buf_is_valid(session.buf) then
						pcall(vim.api.nvim_buf_delete, session.buf, { force = true })
					end
				end)
			end
		end)
	end
end

---The window the cursor left last: a float has no number for `winnr("#")`.
---@type integer?
local left

---Keeps the previous window of a pane's float on the host, so a split made from the
---float splits the host.
---@param view AirtableView
---@param win integer
local function point_previous_at_host(view, win)
	if not vim.api.nvim_win_is_valid(view.host_win) then
		return
	end
	if vim.fn.win_getid(vim.fn.winnr("#")) ~= view.host_win then
		vim.cmd("noautocmd call win_gotoid(" .. view.host_win .. ")")
		vim.cmd("noautocmd call win_gotoid(" .. win .. ")")
	end
end

local function on_win_enter()
	local win = vim.api.nvim_get_current_win()
	local session, view, id = view_of_win(win)
	if session and view and not id then
		if not view.hosting and vim.api.nvim_win_get_buf(win) == session.buf then
			focus_view(session, view)
		end
		return
	end
	if session and view and id then
		local changed = view.last ~= id
		view.last, session.last_pane = id, id
		point_previous_at_host(view, win)
		if changed or view.active ~= id then
			schedule_sync()
		end
		return
	end
	local _, previous, previous_id = view_of_win(left or 0)
	if previous and previous_id and left ~= win and vim.api.nvim_win_is_valid(previous.host_win) then
		vim.cmd("noautocmd call win_gotoid(" .. previous.host_win .. ")")
		vim.cmd("noautocmd call win_gotoid(" .. win .. ")")
		--- The cursor left the view: its border is no longer the active one.
		schedule_sync()
	end
end

---Closes the host window when the user closed one of its floats (`:q`, `<C-w>c`).
---@param session AirtableSession
---@param view AirtableView
local function close_host(session, view)
	if session.closed or session.views[view.host_win] ~= view then
		return
	end
	local normal = vim.tbl_filter(is_normal, vim.api.nvim_tabpage_list_wins(view.tab))
	if #normal > 1 then
		pcall(vim.api.nvim_win_close, view.host_win, true)
	else
		in_host(view, function()
			M.quit(session)
		end)
	end
end

local function set_global_autocmds()
	local group = vim.api.nvim_create_augroup(GROUP, { clear = true })
	vim.api.nvim_create_autocmd(
		{ "WinResized", "VimResized", "WinScrolled", "TabEnter", "BufWinEnter" },
		{ group = group, callback = schedule_sync }
	)
	vim.api.nvim_create_autocmd("WinNew", {
		group = group,
		callback = function()
			local win = vim.api.nvim_get_current_win()
			local owner = is_normal(win) and owners[vim.api.nvim_win_get_buf(win)]
			if owner then
				vim.api.nvim_win_set_buf(win, owner.session.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		callback = function(args)
			local win = tonumber(args.match)
			local session, view, id = view_of_win(win or 0)
			if not (session and view) then
				return
			end
			if not id then
				return schedule_sync()
			end
			if not view.closing and not session.closed then
				view.wins[id], view.placed[id] = nil, nil
				vim.schedule(function()
					close_host(session, view)
				end)
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinLeave", {
		group = group,
		callback = function()
			left = vim.api.nvim_get_current_win()
		end,
	})
	vim.api.nvim_create_autocmd("WinEnter", { group = group, callback = on_win_enter })
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		callback = function()
			for _, session in pairs(sessions) do
				if not session.closed then
					autosave.settle(session)
				end
			end
		end,
	})
end

---@param session AirtableSession
---@return integer[] normal windows of the current tab page showing the record
local function windows_of(session)
	return vim.tbl_filter(function(win)
		return vim.api.nvim_win_get_buf(win) == session.buf and is_normal(win)
	end, vim.api.nvim_tabpage_list_wins(0))
end

---Folds the pane of the cursor to one row, or unfolds it. In the comments, the comment
---under the cursor folds to its first line, or opens.
---@param session AirtableSession
function M.toggle_fold(session)
	local pane = current_pane(session)
	if not pane or pane.kind == "header" then
		return
	end
	local comment, span = M.comment_at_cursor(session)
	if comment and span then
		session.comment_folds[comment.id] = not span.folded
		render_comments(session, pane)
		pcall(vim.api.nvim_win_set_cursor, 0, { span.first + 1, 0 })
		sync()
		return
	end
	session.folded[pane.id] = not session.folded[pane.id] or nil
	sync()
end

---`=`: a folded pane opens, an open one is shown alone, in the whole window.
---@param session AirtableSession
function M.raise(session)
	local pane = current_pane(session)
	if not pane or pane.kind == "header" then
		return
	end
	if session.folded[pane.id] then
		session.folded[pane.id] = nil
	elseif session.zoomed ~= pane.id then
		session.zoomed = pane.id
	end
	sync()
end

---`-`: a pane shown alone opens with the others, an open one folds to one row.
---@param session AirtableSession
function M.lower(session)
	local pane = current_pane(session)
	if not pane or pane.kind == "header" then
		return
	end
	if session.zoomed == pane.id then
		session.zoomed = nil
	else
		session.folded[pane.id] = true
	end
	sync()
end

---Saves what's pending, then closes the record: its window too, unless it is the last.
---@param session AirtableSession
function M.quit(session)
	autosave.settle(session)
	if autosave.is_dirty(session) then
		notify.notify("Not Saved", "unsaved edits, the record stays open", vim.log.levels.WARN)
		return
	end
	local view = current_view(session)
	local buf = session.buf
	if view and vim.api.nvim_get_current_win() ~= view.host_win then
		in_host(view, function()
			vim.cmd("bdelete! " .. buf)
		end)
		return
	end
	vim.cmd("bdelete! " .. buf)
end

---Under this width of the window, the cue after a PR link is short.
M.NARROW = 100

---State, CI and review of each GitHub PR linked in the record (needs prs.nvim), after its
---link. Fetched in the background once per PR, then cached; the cue shows when it arrives.
---@param session AirtableSession
function M.decorate_prs(session)
	if session.closed or not github.available() then
		return
	end
	local view = next(session.views) and select(2, next(session.views))
	local width = view and vim.api.nvim_win_is_valid(view.host_win) and vim.api.nvim_win_get_width(view.host_win) or vim.o.columns
	local narrow = width < M.NARROW
	for _, pane in ipairs(session.panes) do
		if pane.kind ~= "comments" and vim.api.nvim_buf_is_valid(pane.buf) then
			vim.api.nvim_buf_clear_namespace(pane.buf, M.PR_NS, 0, -1)
			for row, line in ipairs(vim.api.nvim_buf_get_lines(pane.buf, 0, -1, false)) do
				local url = line:match("https?://[^%s%)%]>\"']+")
				local repo, number = github.parse(url)
				if repo then
					local info = github.cached(repo, number)
					if info then
						local chunks = { { "  " } }
						vim.list_extend(chunks, github.cue_chunks(info, narrow))
						vim.api.nvim_buf_set_extmark(pane.buf, M.PR_NS, row - 1, 0, {
							virt_text = chunks,
							virt_text_pos = "eol",
						})
					elseif info == nil then
						github.fetch(repo, number, function()
							if not session.pr_scheduled then
								session.pr_scheduled = true
								vim.schedule(function()
									session.pr_scheduled = false
									M.decorate_prs(session)
								end)
							end
						end)
					end
				end
			end
		end
	end
end

M.FILETYPE = "airtable"

--- Own filetype, highlighted with the markdown treesitter parser: markdown highlighting
--- without the user's markdown linters, LSPs, formatters and renderers attaching. They'd
--- flag the layout (blank lines, heading style) and a formatter rewriting the buffer on
--- `:w` would fight the read-only structure.
---@param buf integer
local function set_filetype(buf)
	pcall(vim.treesitter.language.register, "markdown", M.FILETYPE)
	vim.bo[buf].filetype = M.FILETYPE
	--- Formatters configured for every filetype: opt out (conform / LazyVim conventions).
	vim.b[buf].disable_autoformat = true
	vim.b[buf].autoformat = false
	if not pcall(vim.treesitter.start, buf, "markdown") then
		vim.bo[buf].syntax = "markdown"
	end
end

---@param session AirtableSession
---@param spec AirtablePane
---@return AirtablePaneState
local function create_pane(session, spec)
	local pane = vim.tbl_extend("force", spec, {
		regions = {},
		sections = {},
		tick = 0,
		line_count = 0,
		rules = 0,
		rendering = false,
	}) --[[@as AirtablePaneState]]
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	if spec.kind == "comments" then
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].filetype = "airtable_float"
	else
		--- acwrite: `:w` in a pane saves too.
		vim.bo[buf].buftype = "acwrite"
		set_filetype(buf)
		session.edit_bufs[buf] = true
	end
	vim.b[buf].airtable_pane = spec.id
	pane.buf = buf
	owners[buf] = { session = session, pane = pane }
	if spec.kind == "header" then
		session.status_buf = buf
	end
	return pane
end

---@param record AirtableRecord
---@param schema table<string, AirtableFieldInfo>?
---@return AirtableSession
local function create_session(record, schema)
	if next(sessions) == nil then
		set_global_autocmds()
	end
	local buf = vim.api.nvim_create_buf(false, true)
	--- acwrite: `:w` runs BufWriteCmd (save now), and 'modified' tracks unsaved edits.
	vim.bo[buf].buftype = "acwrite"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	set_filetype(buf)
	vim.bo[buf].modifiable = false

	---@type AirtableSession
	local session = {
		buf = buf,
		record_id = record.id,
		record = record,
		schema = schema,
		regions = {},
		baseline = {},
		saving = false,
		pending = false,
		has_saved = false,
		closed = false,
		folded = {},
		comment_folds = {},
		views = {},
		edit_bufs = {},
		panes = {},
	}
	for _, spec in ipairs(panes.resolve(schema)) do
		table.insert(session.panes, create_pane(session, spec))
	end
	session.on_saved = function()
		update_name(session)
		M.decorate_prs(session)
	end
	sessions[buf] = session
	buffers_by_record[record.id] = buf

	vim.keymap.set("n", "q", function()
		M.quit(session)
	end, { buffer = buf, nowait = true, desc = "Save and close the record" })
	update_name(session)
	render_into(session, record)
	for _, pane in ipairs(session.panes) do
		set_keymaps(session, pane)
	end
	set_autocmds(session)
	load_comments(session)
	return session
end

local warned_types = {}

--- `type = "text"` only works for fields whose value is text (or a number).
---@param schema table<string, AirtableFieldInfo>
local function warn_unsupported_types(schema)
	for _, entry in ipairs(config.options.buffer.editable or {}) do
		local field_type = schema[entry.field] and schema[entry.field].type
		if entry.type == "text" and field_type and not render.INLINE_TYPES[field_type] then
			if not warned_types[entry.field] then
				warned_types[entry.field] = true
				notify.notify(
					"Config Error",
					string.format(
						'"buffer.editable" field "%s" is a %s field: type = "text" only supports text and number fields',
						entry.field,
						field_type
					),
					vim.log.levels.WARN
				)
			end
		end
	end
end

--- Field types tell single-line fields apart and reject non-text ones; choices color
--- select values. Cached, so one request per session at most.
local function with_schema(callback)
	api.get_fields(function(schema, err)
		if err then
			notify.notify(err.category, "couldn't load the table's fields: " .. err.message, vim.log.levels.WARN)
			callback(nil)
			return
		end
		warn_unsupported_types(schema)
		callback(schema)
	end)
end

---Shows the record: in the window already showing it in this tab page, else in the
---current window, or in a new one to the right with `split`. From a pane's float, the
---window is the float's host.
---@param session AirtableSession
---@param split boolean?
local function show(session, split)
	local other, view = view_of_win(vim.api.nvim_get_current_win())
	if other and view and vim.api.nvim_get_current_win() ~= view.host_win then
		view.hosting = true
		vim.api.nvim_set_current_win(view.host_win)
		view.hosting = false
	end
	if split then
		vim.cmd("rightbelow vsplit")
	else
		local win = windows_of(session)[1]
		if win then
			vim.api.nvim_set_current_win(win)
			sync()
			local shown = session.views[win]
			if shown then
				focus_view(session, shown)
			end
			return
		end
	end
	local host = vim.api.nvim_get_current_win()
	local _, previous = view_of_win(host)
	if previous then
		previous.hosting = true
	end
	vim.api.nvim_set_current_buf(session.buf)
	if previous then
		previous.hosting = false
	end
	sync()
	local shown = session.views[host]
	if shown then
		focus_view(session, shown)
	end
end

---@param record_id string
---@param opts { focus_field: string?, split: boolean? }? focus_field: put the cursor in that
---  field, in insert mode. split: open it in a vertical split to the right.
function M.open(record_id, opts)
	opts = opts or {}
	notify.loading("fetching the record…")
	with_schema(function(schema)
		api.get_record(record_id, function(record, err)
			if err then
				notify.error(err)
				return
			end
			if not record then
				notify.notify("No Record", string.format('no record found for id "%s"', record_id), vim.log.levels.INFO)
				return
			end

			last_record_id = record.id
			local buf = buffers_by_record[record.id]
			local session = buf and sessions[buf]
			if session and vim.api.nvim_buf_is_valid(buf) then
				session.schema = schema or session.schema
				render_into(session, record, { preserve_dirty = true })
				autosave.reset_status(session)
				update_name(session)
			else
				session = create_session(record, schema)
			end

			show(session, opts.split)
			if opts.focus_field then
				M.focus_field(session, opts.focus_field)
			end
		end)
	end)
end

---Puts the cursor in a pane of the record, in the view of the current tab page.
---@param session AirtableSession
---@param id string
---@return integer? win its float
function M.focus_pane(session, id)
	local view = current_view(session)
	return view and focus_pane(session, view, id) or nil
end

---@param buf integer a host buffer
---@return AirtableView[]
function M._views(buf)
	local session = sessions[buf]
	return session and vim.tbl_values(session.views) or {}
end

function M._sync()
	sync()
end

return M
