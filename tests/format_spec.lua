local helpers = require("tests.helpers")
local format = require("airtable.format")
local style = require("airtable.style")

-- 2026-01-15T10:30:00Z
local NOON_ISH = 1768473000

describe("format", function()
	before_each(function()
		helpers.setup()
	end)

	it("shows date-times in local time, not UTC", function()
		local text = "2026-01-15T10:30:00.000Z"
		assert.equals(NOON_ISH, format.parse_utc(text))
		assert.equals(os.date("%H:%M", NOON_ISH), format.date(text, "time"))
		assert.equals(os.date("%d/%m/%Y - %H:%M", NOON_ISH), format.date(text, "datetime"))
	end)

	it("drops the year of a short date only in the current year", function()
		local now = NOON_ISH + 86400
		assert.equals(os.date("%d/%m", NOON_ISH), format.date("2026-01-15T10:30:00.000Z", "short_date", now))
		assert.equals("15/01/2025", format.date("2025-01-15T10:30:00.000Z", "short_date", now))
	end)

	it("shows relative dates", function()
		local text = "2026-01-15T10:30:00.000Z"
		assert.equals("just now", format.date(text, "relative", NOON_ISH + 30))
		assert.equals("3h ago", format.date(text, "relative", NOON_ISH + 3 * 3600))
		assert.equals("2d ago", format.date(text, "relative", NOON_ISH + 2 * 86400))
	end)

	it("leaves text that isn't a date-time alone", function()
		assert.equals("2026-01-15", format.date("2026-01-15", "datetime"))
		assert.equals("hello", format.display("hello", nil, "datetime"))
	end)

	it("lists each value of a multi-valued field", function()
		assert.same({ "a", "b" }, format.values({ "a", "b" }))
		assert.same({ "Ann", "Bob" }, format.values({ { id = "u1", name = "Ann" }, { id = "u2", name = "Bob" } }))
		assert.same({ "Ann" }, format.values({ id = "u1", email = "a@x", name = "Ann" }))
		assert.same({}, format.values(nil))
		assert.equals("a, b", format.field({ "a", "b" }))
		assert.equals("3", format.field(3))
	end)
end)

describe("style", function()
	it("classifies keys by whole words, a plural allowed", function()
		assert.equals("pill", style.classify("Status"))
		assert.equals("pill", style.classify("QA Assignee"))
		assert.equals("pill", style.classify("Reviewers"))
		assert.equals("heading", style.classify("ticket_name"))
		assert.equals("heading", style.classify("ticketId"))
		assert.equals("plain", style.classify("Paid"))
		assert.equals("plain", style.classify("Hidden notes"))
		assert.equals("plain", style.classify("Prototype"))
		assert.equals("plain", style.classify(42))
	end)

	it("colors a value like its Airtable choice, else by a stable hash", function()
		assert.equals("#F82B60", style.value_color("redBright", "Todo"))
		assert.equals(style.color_for_value("Ann"), style.value_color(nil, "Ann"))
		assert.equals(style.color_for_value("Ann"), style.color_for_value("Ann"))
	end)
end)
