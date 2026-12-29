local M = {}

local accounts = {
	{ name = "work", cmd = "claude", dir = "~/.claude" },
	{ name = "personal", cmd = "claude-personal", dir = "~/.claude-personal" },
}

local function absolute(path)
	return vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(path), ":p"))
end

for _, profile in ipairs(accounts) do
	profile.dir = absolute(profile.dir)
end

local state_file = vim.fn.stdpath("state") .. "/claude-account"
local function find(name)
	for index, profile in ipairs(accounts) do
		if profile.name == name then
			return profile, index
		end
	end
end

local function initial_profile()
	local dir = vim.env.CLAUDE_CONFIG_DIR
	if dir and dir ~= "" then
		dir = absolute(dir)
		for _, profile in ipairs(accounts) do
			if profile.dir == dir then
				return profile
			end
		end
		return { name = vim.fs.basename(dir) or dir, cmd = "claude", dir = dir }
	end
	local ok, lines = pcall(vim.fn.readfile, state_file, "", 1)
	return (ok and find(lines[1])) or accounts[1]
end

local current = initial_profile()
local switching = false

function M.current()
	return current
end

local function configure(profile, options)
	-- The pinned plugin reads the directory once when its lockfile module loads.
	-- Keep that cache in sync with the child environment, including on startup.
	require("claudecode.lockfile").lock_dir = profile.dir .. "/ide"
	options.terminal_cmd = profile.cmd
	options.env = vim.tbl_extend("force", options.env or {}, { CLAUDE_CONFIG_DIR = profile.dir })
	return options
end

function M.setup(options)
	require("claudecode").setup(configure(current, options))
	vim.api.nvim_create_user_command("ClaudeAccount", function(args)
		M.switch(args.args ~= "" and args.args or nil)
	end, {
		nargs = "?",
		desc = "Switch Claude account",
		complete = function(prefix)
			return vim.tbl_filter(
				function(name)
					return vim.startswith(name, prefix)
				end,
				vim.tbl_map(function(profile)
					return profile.name
				end, accounts)
			)
		end,
	})
end

local function save(profile)
	vim.fn.mkdir(vim.fs.dirname(state_file), "p")
	local temporary = ("%s.%d.%s.tmp"):format(state_file, vim.fn.getpid(), tostring(vim.uv.hrtime()))
	local ok, failure = pcall(function()
		assert(vim.fn.writefile({ profile.name }, temporary) == 0, "could not write the profile")
		local moved, err = vim.uv.fs_rename(temporary, state_file)
		assert(moved, err)
	end)
	if not ok then
		vim.uv.fs_unlink(temporary)
		error(failure)
	end
end

local function reconnect(claude, terminal, profile)
	local config = configure(profile, claude.state.config)
	terminal.setup(config.terminal, config.terminal_cmd, config.env)
	local started, err = claude.start(false)
	assert(started, err)
end

local function is_running(job)
	return job and job > 0 and vim.fn.jobwait({ job }, 0)[1] == -1
end

local function terminal_status(terminal)
	local buf = terminal.get_active_terminal_bufnr()
	if not buf then
		return
	end
	local visible = vim.iter(vim.fn.win_findbuf(buf)):any(function(win)
		return not vim.api.nvim_win_get_config(win).hide
	end)
	return vim.bo[buf].channel, visible
end

function M.switch(name)
	if switching then
		vim.notify("A Claude account switch is already in progress", vim.log.levels.WARN)
		return
	end
	local _, index = find(current.name)
	local target = name and find(name) or nil
	if name and not target then
		vim.notify("Unknown Claude account: " .. name, vim.log.levels.WARN)
		return
	end
	target = target or accounts[(index or 0) % #accounts + 1]
	if target == current then
		return
	end
	if vim.fn.executable(target.cmd) ~= 1 then
		vim.notify("Claude command is unavailable: " .. target.cmd, vim.log.levels.ERROR)
		return
	end

	switching = true
	local claude = require("claudecode")
	local terminal = require("claudecode.terminal")
	local old = current
	local old_job, was_visible
	local reconnect_attempted = false
	local terminal_closed = false
	local ok, failure = pcall(function()
		old_job, was_visible = terminal_status(terminal)
		if
			is_running(old_job)
			and vim.fn.confirm(
					("Close the %s Claude session and switch to %s?"):format(old.name, target.name),
					"&Switch\n&Cancel",
					2
				)
				~= 1
		then
			return
		end
		if old_job then
			terminal.close()
			terminal_closed = true
			assert(not is_running(old_job), "the previous Claude process is still running")
			assert(not is_running(terminal_status(terminal)), "Claude reopened during the account switch")
		end
		if claude.state.server then
			local stopped, err = claude.stop()
			assert(stopped, err)
		end
		reconnect_attempted = true
		reconnect(claude, terminal, target)
		save(target)
		current = target
	end)

	local recovery_ok, recovery_err = true, nil
	if not ok and reconnect_attempted then
		recovery_ok, recovery_err = pcall(function()
			if claude.state.server then
				local stopped, err = claude.stop()
				assert(stopped, err)
			end
			reconnect(claude, terminal, old)
		end)
	end
	local reopen_ok, reopen_err = true, nil
	if was_visible and terminal_closed and not is_running(old_job) and recovery_ok then
		reopen_ok, reopen_err = pcall(terminal.open)
	end
	switching = false
	if not ok then
		local detail = recovery_ok and ""
			or ("\nCould not restore the previous IDE connection: " .. tostring(recovery_err))
		vim.notify("Claude account switch failed: " .. tostring(failure) .. detail, vim.log.levels.ERROR)
	elseif current == target then
		local usage = package.loaded["neotredis.claude_usage"]
		if usage then
			usage.profile_changed()
		end
		vim.notify("Claude account: " .. target.name)
	end
	if not reopen_ok then
		vim.notify("Could not reopen Claude: " .. tostring(reopen_err), vim.log.levels.WARN)
	end
end

return M
