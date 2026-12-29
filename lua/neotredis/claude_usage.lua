-- Shows the *real* Claude Code account rate-limit usage (5-hour session
-- window and 7-day weekly window) in the statusline and via `:ClaudeUsage`.
--
-- This reads Anthropic's own OAuth usage endpoint -- the same source Claude
-- Code's built-in statusline and `/usage` command use -- rather than
-- estimating token counts from local JSONL transcripts (which is all
-- log-parsing tools like ccusage can do, and which can't reflect the actual
-- account limit percentage).
--
-- That endpoint is known to 429 aggressively under frequent polling
-- (anthropics/claude-code#31637, #31021) -- confirmed in practice, not just
-- theory: this account got 429'd during development. So on a 429 we back off
-- exponentially (5m, 10m, 20m, ... capped at 30m) instead of hammering it on
-- a fixed interval, and the lualine component shows a distinct "429"
-- indicator rather than going silently blank, so a persistent throttle
-- doesn't look identical to "not working". The component still only ever
-- reads the cache -- it never makes a network call on the redraw path.

local M = {}

local REFRESH_MS = 5 * 60 * 1000 -- base background poll interval
local MAX_BACKOFF_MS = 30 * 60 * 1000 -- cap for 429 backoff
local MIN_ATTEMPT_GAP_S = 30 -- floor between any two network attempts, manual or scheduled
local account = require("neotredis.claude_account")
local USAGE_URL = "https://api.anthropic.com/api/oauth/usage"

local caches = {}
local timer
local generation = 0

local function active_cache()
	local profile = account.current()
	local cache = caches[profile.dir]
	if not cache then
		cache = {
			profile = profile,
			text = "🤖 " .. profile.name,
			last_attempt_at = 0,
			consecutive_429s = 0,
			callbacks = {},
		}
		caches[profile.dir] = cache
	end
	return cache
end

local function read_token(credentials_path)
	if vim.fn.filereadable(credentials_path) == 0 then
		return nil
	end
	local ok, lines = pcall(vim.fn.readfile, credentials_path)
	if not ok or not lines or #lines == 0 then
		return nil
	end
	local ok2, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
	if not ok2 or type(decoded) ~= "table" then
		return nil
	end
	return decoded.claudeAiOauth and decoded.claudeAiOauth.accessToken or nil
end

-- Converts an ISO-8601 UTC timestamp ("2026-07-13T14:40:00.09Z" or
-- "...+00:00") to a Unix epoch. os.time() assumes the table it's given is
-- local time, so we measure the local/UTC skew and shift by it.
local function iso_to_epoch(iso)
	if not iso then
		return nil
	end
	local y, mo, d, h, mi, s = iso:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return nil
	end
	local t = {
		year = tonumber(y),
		month = tonumber(mo),
		day = tonumber(d),
		hour = tonumber(h),
		min = tonumber(mi),
		sec = tonumber(s),
	}
	local as_local = os.time(t)
	local skew = os.difftime(as_local, os.time(os.date("!*t", as_local)))
	return as_local + skew
end

local function format_countdown(epoch)
	if not epoch then
		return "?"
	end
	local secs = epoch - os.time()
	if secs <= 0 then
		return "now"
	end
	local h = math.floor(secs / 3600)
	local m = math.floor((secs % 3600) / 60)
	if h > 0 then
		return string.format("%dh%02dm", h, m)
	end
	return string.format("%dm", m)
end

local function severity_group(pct)
	if pct == nil then
		return "Comment"
	elseif pct >= 90 then
		return "DiagnosticError"
	elseif pct >= 70 then
		return "DiagnosticWarn"
	else
		return "DiagnosticOk"
	end
end

-- Keep the profile visible before the first successful request. Stale usage
-- for that profile remains useful when its latest refresh fails.
local function update_display(cache)
	local label = "🤖 " .. cache.profile.name
	if cache.five_hour and cache.weekly then
		cache.text = string.format(
			"%s 5h:%d%% wk:%d%%",
			label,
			math.floor(cache.five_hour.utilization + 0.5),
			math.floor(cache.weekly.utilization + 0.5)
		)
	elseif cache.last_error and cache.last_error:match("429") then
		cache.text = label .. " 429"
	elseif cache.last_error and not cache.last_error:match("^not logged in") then
		cache.text = label .. " …"
	else
		cache.text = label
	end
end

local function on_response(cache, res)
	cache.fetching = false
	if res.code ~= 0 or not res.stdout or res.stdout == "" then
		cache.last_error = "curl failed (exit " .. tostring(res.code) .. ")"
		update_display(cache)
		return
	end
	local body, status = res.stdout:match("^(.*)\n(%d+)%s*$")
	if not status then
		cache.last_error = "unexpected curl output"
		update_display(cache)
		return
	end
	if status == "429" then
		cache.last_error = "rate limited by Anthropic (429)"
		update_display(cache)
		return
	end
	if status ~= "200" then
		cache.last_error = "HTTP " .. status
		update_display(cache)
		return
	end
	local ok, decoded = pcall(vim.json.decode, body)
	if not ok or type(decoded) ~= "table" or not decoded.five_hour or not decoded.seven_day then
		cache.last_error = "bad response body"
		update_display(cache)
		return
	end
	cache.five_hour = decoded.five_hour
	cache.weekly = decoded.seven_day
	cache.last_error = nil
	update_display(cache)
end

-- Coalesce and rate-limit requests independently for each profile.
local function fetch(cache, callback)
	if cache.fetching then
		table.insert(cache.callbacks, callback)
		return
	end
	if (os.time() - cache.last_attempt_at) < MIN_ATTEMPT_GAP_S then
		callback()
		return
	end
	local credentials_path = cache.profile.dir .. "/.credentials.json"
	local token = read_token(credentials_path)
	if not token then
		cache.last_error = "not logged in (no " .. credentials_path .. ")"
		update_display(cache)
		callback()
		return
	end
	table.insert(cache.callbacks, callback)
	cache.fetching = true
	cache.last_attempt_at = os.time()
	vim.system({
		"curl",
		"-s",
		"--max-time",
		"10",
		"-H",
		"Authorization: Bearer " .. token,
		"-H",
		"anthropic-beta: oauth-2025-04-20",
		"-w",
		"\n%{http_code}",
		USAGE_URL,
	}, { text = true }, function(res)
		vim.schedule(function()
			on_response(cache, res)
			local callbacks = cache.callbacks
			cache.callbacks = {}
			for _, done in ipairs(callbacks) do
				done()
			end
		end)
	end)
end

local function schedule_next(delay_ms)
	timer = timer or assert(vim.uv.new_timer())
	timer:stop()
	local scheduled_generation = generation
	timer:start(
		delay_ms,
		0,
		vim.schedule_wrap(function()
			if generation ~= scheduled_generation then
				return
			end
			local cache = active_cache()
			fetch(cache, function()
				if generation ~= scheduled_generation then
					return
				end
				local next_delay = REFRESH_MS
				if cache.last_error and cache.last_error:match("429") then
					cache.consecutive_429s = cache.consecutive_429s + 1
					next_delay = math.min(REFRESH_MS * (2 ^ cache.consecutive_429s), MAX_BACKOFF_MS)
				else
					cache.consecutive_429s = 0
				end
				schedule_next(next_delay)
			end)
		end)
	)
end

function M.profile_changed()
	generation = generation + 1
	schedule_next(0)
	vim.cmd.redrawstatus()
end

--- Lualine component: returns the cached display string. Never blocks and
--- never makes a network call -- safe to call on every redraw.
function M.statusline()
	return active_cache().text
end

--- Lualine `color` field: tints the component by whichever of the two
--- windows is closer to its limit, reusing the built-in Diagnostic* colors.
--- Falls back to a dim `Comment` tint for the "429"/pending placeholders.
function M.color()
	local cache = active_cache()
	if not cache.text or cache.text == "" then
		return {}
	end
	local group
	if cache.five_hour and cache.weekly then
		group = severity_group(math.max(cache.five_hour.utilization, cache.weekly.utilization))
	else
		group = "Comment"
	end
	local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
	if ok and hl and hl.fg then
		return { fg = string.format("#%06x", hl.fg) }
	end
	return {}
end

--- `:ClaudeUsage` -- forces a refresh (subject to the same rate-limit floor
--- as the background timer) and notifies with both windows and their reset
--- countdowns.
function M.show()
	local cache = active_cache()
	local requested_generation = generation
	fetch(cache, function()
		if requested_generation ~= generation then
			return
		end
		if not cache.five_hour or not cache.weekly then
			vim.notify(
				"Claude usage unavailable" .. (cache.last_error and (": " .. cache.last_error) or ""),
				vim.log.levels.WARN,
				{ title = "Claude Usage" }
			)
			return
		end
		local lines = {
			string.format(
				"Session (5h): %d%%  resets in %s",
				math.floor(cache.five_hour.utilization + 0.5),
				format_countdown(iso_to_epoch(cache.five_hour.resets_at))
			),
			string.format(
				"Weekly (7d):  %d%%  resets in %s",
				math.floor(cache.weekly.utilization + 0.5),
				format_countdown(iso_to_epoch(cache.weekly.resets_at))
			),
		}
		if cache.last_error then
			table.insert(lines, "(latest refresh: " .. cache.last_error .. ")")
		end
		vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "Claude Usage" })
	end)
end

vim.api.nvim_create_user_command("ClaudeUsage", function()
	M.show()
end, { desc = "Show Claude Code 5-hour and weekly usage limits" })

schedule_next(0)

return M
