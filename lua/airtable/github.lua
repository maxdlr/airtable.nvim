--- GitHub PR links, through prs.nvim. Without it, none of this shows up.

local M = {}

---@return table? prs.hover
local function hover()
	local ok, mod = pcall(require, "prs.hover")
	return ok and mod or nil
end

---@return boolean
function M.available()
	return hover() ~= nil
end

---@param url string?
---@return string? repo owner/name
---@return integer? number
function M.parse(url)
	local h = hover()
	if h and url then
		return h.parse_url(url)
	end
end

---The PR under the cursor: a PR URL, or an `owner/repo#123` reference when prs.nvim reads them.
---@param url string? the URL under the cursor, for a prs.nvim without `ref_under_cursor`
---@return string? repo owner/name
---@return integer? number
function M.ref_at_cursor(url)
	local h = hover()
	if h and type(h.ref_under_cursor) == "function" then
		local repo, number = h.ref_under_cursor()
		if repo then
			return repo, number
		end
	end
	return M.parse(url)
end

---@return boolean false when the cursor isn't on a PR link
function M.hover_at_cursor()
	local h = hover()
	return h ~= nil and h.at_cursor()
end

---@param repo string
---@param number integer
function M.open(repo, number)
	require("prs").view(number, repo)
end

---@class AirtablePrInfo
---@field state 'draft'|'open'|'merged'|'closed'
---@field icon string
---@field color string hex or highlight group
---@field counts table<string, integer> checks by state: success, failure, pending, skipped
---@field review string? the PR's review decision (APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED)
---@field reviewers { login: string, state: string }[]

---@type table<string, AirtablePrInfo|false> "owner/repo#12" -> what a fetch found; false when it failed
local cache = {}
---@type table<string, fun()[]> callbacks of the fetches in flight
local pending = {}
---Bumped by `reset`: a fetch started before it must not fill the new cache.
local generation = 0

---@param repo string
---@param number integer
---@return string
local function key(repo, number)
	return string.format("%s#%d", repo, number)
end

---prs.nvim's own look (icons, colors) when it offers it, else a plain one.
---@return table?
local function prs_style()
	local ok, mod = pcall(require, "prs.style")
	return ok and type(mod) == "table" and mod or nil
end

local STATES = {
	DRAFT = { icon = "○", color = "Comment" },
	OPEN = { icon = "●", color = "DiagnosticOk" },
	MERGED = { icon = "●", color = "Special" },
	CLOSED = { icon = "●", color = "DiagnosticError" },
}

---The ones the CI summary shows, in order.
local CHECKS = {
	{ state = "success", icon = "✓", hl = "DiagnosticOk" },
	{ state = "failure", icon = "✗", hl = "DiagnosticError" },
	{ state = "pending", icon = "●", hl = "DiagnosticWarn" },
	{ state = "skipped", icon = "⊘", hl = "Comment" },
}

local REVIEWS = {
	APPROVED = { icon = "✓", hl = "DiagnosticOk", text = "approved" },
	CHANGES_REQUESTED = { icon = "✗", hl = "DiagnosticError", text = "changes requested" },
	REVIEW_REQUIRED = { icon = "○", hl = "DiagnosticWarn", text = "review required" },
}

---@param pr PrsPullRequest
---@return AirtablePrInfo
function M.info(pr)
	local name = (pr.state == "OPEN" and pr.is_draft) and "DRAFT" or (pr.state or "OPEN")
	local look = STATES[name] or STATES.OPEN
	local style = prs_style()
	if style and type(style.pr_state_style) == "function" then
		local ok, found = pcall(style.pr_state_style, pr)
		if ok and type(found) == "table" and found.icon and found.color then
			look = found
		end
	end
	local counts = {}
	for _, check in ipairs(pr.checks or {}) do
		counts[check.state] = (counts[check.state] or 0) + 1
	end
	return {
		state = name:lower(),
		icon = look.icon,
		color = look.color,
		counts = counts,
		review = pr.review_decision,
		reviewers = vim.tbl_map(function(reviewer)
			return { login = reviewer.login, state = reviewer.state }
		end, pr.reviewers or {}),
	}
end

---The PR's state as a faint cue after its link, in chunks: `● open · CI ✓ 12 ✗ 1 · ✓ approved`,
---then the reviewers. Narrow: `● open · CI ✓ · ✓`.
---@param info AirtablePrInfo
---@param narrow boolean?
---@return { [1]: string, [2]: string? }[]
function M.cue_chunks(info, narrow)
	local ui = require("airtable.ui")
	local chunks = { { info.icon .. " " .. info.state, ui.fg(info.color) } }
	local function separator()
		table.insert(chunks, { " · ", "AirtableCue" })
	end

	local shown = vim.tbl_filter(function(check)
		return (info.counts[check.state] or 0) > 0
	end, CHECKS)
	if #shown > 0 then
		separator()
		table.insert(chunks, { "CI ", "AirtableCue" })
		if narrow then
			local worst = vim.iter(shown):find(function(check)
				return check.state == "failure"
			end) or vim.iter(shown):find(function(check)
				return check.state == "pending"
			end) or shown[1]
			table.insert(chunks, { worst.icon, worst.hl })
		else
			for i, check in ipairs(shown) do
				table.insert(chunks, { (i > 1 and " " or "") .. check.icon .. " " .. info.counts[check.state], check.hl })
			end
		end
	end

	local review = REVIEWS[info.review or ""]
	if review then
		separator()
		table.insert(chunks, { narrow and review.icon or (review.icon .. " " .. review.text), review.hl })
	end

	if not narrow and #info.reviewers > 0 then
		local style = prs_style()
		table.insert(chunks, { "  ", "AirtableCue" })
		for i, reviewer in ipairs(info.reviewers) do
			local look = style and type(style.review) == "function" and style.review(reviewer.state) or nil
			table.insert(chunks, { (i > 1 and " " or "") .. (look and look.icon or "·") .. reviewer.login, look and look.hl or "Comment" })
		end
	end
	return chunks
end

---What a fetch already found: false if it failed, nil if not fetched yet.
---@param repo string
---@param number integer
---@return AirtablePrInfo|false|nil
function M.cached(repo, number)
	return cache[key(repo, number)]
end

---Fetches a PR's state in the background, once per session unless `reset`. Never blocks.
---@param repo string
---@param number integer
---@param callback fun(info: AirtablePrInfo|false)
function M.fetch(repo, number, callback)
	local k = key(repo, number)
	if cache[k] ~= nil then
		callback(cache[k])
		return
	end
	if pending[k] then
		table.insert(pending[k], function()
			callback(cache[k])
		end)
		return
	end
	local ok, pr_api = pcall(require, "prs.pr")
	if not ok or type(pr_api.fetch) ~= "function" then
		cache[k] = false
		callback(false)
		return
	end
	pending[k] = {}
	local started = generation
	pr_api.fetch(repo, number, function(pr, err)
		if started ~= generation then
			return
		end
		cache[k] = (not err and pr) and M.info(pr) or false
		local waiting = pending[k]
		pending[k] = nil
		callback(cache[k])
		for _, fn in ipairs(waiting) do
			fn()
		end
	end)
end

---Forgets every fetched PR (the record is refreshed).
function M.reset()
	cache, pending = {}, {}
	generation = generation + 1
end

return M
