vim.opt.runtimepath:prepend(vim.fn.getcwd())
local function check(expected, actual)
	assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

local state_dir = vim.fn.tempname()
local stdpath = vim.fn.stdpath
vim.fn.stdpath = function(kind)
	return kind == "state" and state_dir or stdpath(kind)
end
local work = vim.fs.normalize(vim.fn.expand("~/.claude"))
local personal = vim.fs.normalize(vim.fn.expand("~/.claude-personal"))
local saved = state_dir .. "/claude-account"
vim.fn.mkdir(state_dir, "p")
vim.fn.writefile({ "personal" }, saved)
vim.env.CLAUDE_CONFIG_DIR = work
vim.fn.executable = function()
	return 1
end
local lockfile = {}
package.loaded["claudecode.lockfile"] = lockfile

local changes = {}
local running, confirmation, active_buf = false, 1, nil
local terminal = {}
function terminal.setup(_, cmd, env)
	check(env.CLAUDE_CONFIG_DIR .. "/ide", lockfile.lock_dir)
	table.insert(changes, "setup " .. cmd)
end
function terminal.get_active_terminal_bufnr()
	return active_buf
end
function terminal.close()
	table.insert(changes, "close")
	running, active_buf = false, nil
end
function terminal.open()
	table.insert(changes, "reopen")
end
vim.fn.confirm = function()
	return confirmation
end
vim.fn.jobwait = function()
	return { running and -1 or 0 }
end
package.loaded["claudecode.terminal"] = terminal

local claude = { state = {} }
local fail
function claude.setup(opts)
	claude.state.config, claude.state.server = opts, true
end
function claude.stop()
	table.insert(changes, "stop " .. lockfile.lock_dir)
	claude.state.server = nil
	return true
end
function claude.start()
	table.insert(changes, "start " .. lockfile.lock_dir)
	if fail == lockfile.lock_dir then
		return false, "simulated connection failure"
	end
	claude.state.server = true
	return true
end
package.loaded["claudecode"] = claude

local account = require("neotredis.claude_account")
account.setup({ terminal = {} })
check("work", account.current().name)
check(work .. "/ide", lockfile.lock_dir)
check(work, claude.state.config.env.CLAUDE_CONFIG_DIR)

local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_call(buf, function()
	assert(vim.fn.jobstart({ "cat" }, { term = true }) > 0)
end)
active_buf, running, confirmation = buf, true, 2
account.switch("personal")
check({}, changes)
check("work", account.current().name)
check(true, running)

confirmation = 1
account.switch("personal")
check({ "close", "stop " .. work .. "/ide", "setup claude-personal", "start " .. personal .. "/ide" }, changes)
check("personal", account.current().name)
check({ "personal" }, vim.fn.readfile(saved))

changes = {}
vim.api.nvim_set_current_buf(buf)
active_buf, running, fail = buf, true, work .. "/ide"
account.switch("work")
check({
	"close",
	"stop " .. personal .. "/ide",
	"setup claude",
	"start " .. work .. "/ide",
	"setup claude-personal",
	"start " .. personal .. "/ide",
	"reopen",
}, changes)
check("personal", account.current().name)
check({ "personal" }, vim.fn.readfile(saved))
check(personal, claude.state.config.env.CLAUDE_CONFIG_DIR)

local pending = {}
local readfile = vim.fn.readfile
local filereadable = vim.fn.filereadable
vim.fn.filereadable = function(path)
	return path:match("%.credentials%.json$") and 1 or filereadable(path)
end
vim.fn.readfile = function(path, ...)
	if path:match("%.credentials%.json$") then
		local token = path:sub(1, #personal + 1) == personal .. "/" and "personal-test" or "work-test"
		return { vim.json.encode({ claudeAiOauth = { accessToken = token } }) }
	end
	return readfile(path, ...)
end
vim.system = function(argv, _, callback)
	local token = argv[6]:match("Bearer (.*)$")
	check(true, token ~= nil)
	pending[token] = callback
	return {}
end
local usage = require("neotredis.claude_usage")
assert(vim.wait(1000, function()
	return pending["personal-test"] ~= nil
end))
fail = nil
account.switch("work")
assert(vim.wait(1000, function()
	return pending["work-test"] ~= nil
end))
local function response(percent)
	return {
		code = 0,
		stdout = vim.json.encode({
			five_hour = { utilization = percent },
			seven_day = { utilization = percent },
		}) .. "\n200",
	}
end
pending["work-test"](response(32))
pending["personal-test"](response(85))
assert(vim.wait(1000, function()
	return usage.statusline():find("32%%") ~= nil
end))
check("🤖 work 5h:32% wk:32%", usage.statusline())
account.switch("personal")
check("🤖 personal 5h:85% wk:85%", usage.statusline())
vim.env.CLAUDE_CONFIG_DIR = nil
package.loaded["neotredis.claude_account"] = nil
check("personal", require("neotredis.claude_account").current().name)
print("Claude profile switching and usage passed")
