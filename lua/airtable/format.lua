-- Airtable values as text: what the picker, the record buffer and the filters show and
-- compare.

local config = require("airtable.config")

local M = {}

-- Flattens linked records/multi-select (array) and collaborators ({id,email,name} or
-- an array of those) to plain comma-separated text.
---@param value any
---@return string
function M.field(value)
	return table.concat(M.values(value), ", ")
end

---Each value of a multi-valued field (multi-select, collaborators, links), else the
---single one; nothing for an empty field.
---@param value any
---@return string[]
function M.values(value)
	if value == nil or value == vim.NIL then
		return {}
	end
	if type(value) ~= "table" then
		return { tostring(value) }
	end
	if value.name then
		return { tostring(value.name) }
	end
	local parts = {}
	for _, item in ipairs(value) do
		if type(item) == "table" then
			table.insert(parts, tostring(item.name or item.id or vim.inspect(item)))
		else
			table.insert(parts, tostring(item))
		end
	end
	return parts
end

---A collaborator ({id, email, name}) or a list of them.
---@param raw any
---@return boolean
function M.is_person(raw)
	if type(raw) ~= "table" then
		return false
	end
	local first = raw.email and raw or raw[1]
	return type(first) == "table" and first.email ~= nil
end

---@param raw any a collaborator or a list of them
---@return table[]
function M.people(raw)
	if type(raw) ~= "table" then
		return {}
	end
	if raw.email then
		return { raw }
	end
	return vim.tbl_filter(function(person)
		return type(person) == "table"
	end, raw)
end

---@alias AirtableDateFormat 'datetime'|'date'|'time'|'short_date'|'relative'

M.DATE_FORMATS = { "datetime", "date", "time", "short_date", "relative" }

-- Placeholders: {DD} {MM} {YYYY} {HH} {mm}. Overridable via config.date_formats.
local DEFAULT_DATE_TEMPLATES = {
	datetime = "{DD}/{MM}/{YYYY} - {HH}:{mm}",
	date = "{DD}/{MM}/{YYYY}",
	time = "{HH}:{mm}",
	short_date = "{DD}/{MM}",
	short_date_with_year = "{DD}/{MM}/{YYYY}",
}

---@param text string
---@return boolean
function M.looks_like_date(text)
	return text:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d") ~= nil
end

---Airtable sends date-times in UTC ("…Z").
---@param text string
---@return integer? unix time
function M.parse_utc(text)
	local y, mo, d, h, mi, s = text:match("^(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d):?(%d*)")
	if not y then
		return nil
	end
	local t = {
		year = tonumber(y),
		month = tonumber(mo),
		day = tonumber(d),
		hour = tonumber(h),
		min = tonumber(mi),
		sec = tonumber(s) or 0,
	}
	-- os.time reads the table as local time: correct by the local UTC offset at that time.
	local as_local = os.time(t)
	local utc_offset = os.difftime(as_local, os.time(os.date("!*t", as_local) --[[@as osdateparam]]))
	return as_local + utc_offset
end

---@param time integer unix time
---@param now integer? unix time, for tests
---@return string e.g. "3d ago"
function M.ago(time, now)
	local diff = math.max(0, (now or os.time()) - time)
	if diff < 60 then
		return "just now"
	elseif diff < 3600 then
		return string.format("%dm ago", math.floor(diff / 60))
	elseif diff < 86400 then
		return string.format("%dh ago", math.floor(diff / 3600))
	elseif diff < 86400 * 30 then
		return string.format("%dd ago", math.floor(diff / 86400))
	elseif diff < 86400 * 365 then
		return string.format("%dmo ago", math.floor(diff / (86400 * 30)))
	end
	return string.format("%dy ago", math.floor(diff / (86400 * 365)))
end

---In local time. Text that isn't a date-time comes back unchanged.
---@param text string
---@param mode AirtableDateFormat
---@param now integer? unix time, for tests
---@return string
function M.date(text, mode, now)
	local time = M.parse_utc(text)
	if not time then
		return text
	end
	if mode == "relative" then
		return M.ago(time, now)
	end
	local fields = os.date("*t", time) --[[@as osdate]]
	local resolved_mode = mode
	if mode == "short_date" and fields.year ~= tonumber(os.date("%Y", now or os.time())) then
		resolved_mode = "short_date_with_year"
	end
	local configured = config.options.date_formats and config.options.date_formats[resolved_mode]
	local template = configured or DEFAULT_DATE_TEMPLATES[resolved_mode]
	return (template:gsub("{(%a+)}", {
		DD = string.format("%02d", fields.day),
		MM = string.format("%02d", fields.month),
		YYYY = tostring(fields.year),
		HH = string.format("%02d", fields.hour),
		mm = string.format("%02d", fields.min),
	}))
end

---A field's value as shown: dates in `date_format`, or `default_mode` when the value
---looks like one.
---@param raw_value any
---@param date_format AirtableDateFormat?
---@param default_mode AirtableDateFormat?
---@return string
function M.display(raw_value, date_format, default_mode)
	local text = M.field(raw_value)
	if text == "" then
		return text
	end
	local mode = date_format or (M.looks_like_date(text) and default_mode or nil)
	return mode and M.date(text, mode) or text
end

return M
