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

---@type table<string, string|false> "owner/repo#12" -> summary; false when the fetch failed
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

---@param pr PrsPullRequest
---@return string e.g. "open · CI ✓ · approved"
function M.summarize(pr)
	local parts = { pr.is_draft and pr.state == "OPEN" and "draft" or (pr.state or ""):lower() }
	local failed, waiting = false, false
	for _, check in ipairs(pr.checks or {}) do
		failed = failed or check.state == "failure"
		waiting = waiting or check.state == "pending"
	end
	if #(pr.checks or {}) > 0 then
		table.insert(parts, "CI " .. (failed and "✗" or waiting and "…" or "✓"))
	end
	local review = ({
		APPROVED = "approved",
		CHANGES_REQUESTED = "changes requested",
		REVIEW_REQUIRED = "review required",
	})[pr.review_decision or ""]
	if review then
		table.insert(parts, review)
	end
	return table.concat(parts, " · ")
end

---What a fetch already found: its summary, false if it failed, nil if not fetched yet.
---@param repo string
---@param number integer
---@return string|false|nil
function M.cached(repo, number)
	return cache[key(repo, number)]
end

---Fetches a PR's state in the background, once per session unless `reset`. Never blocks.
---@param repo string
---@param number integer
---@param callback fun(summary: string|false)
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
		cache[k] = (not err and pr) and M.summarize(pr) or false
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
