vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.opt.runtimepath:prepend(vim.fn.stdpath("data") .. "/lazy/sidekick.nvim")

local function check(expected, actual)
	assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

local attached, messages, toggles = {}, {}, {}
local picked, choose
local setup = false
vim.ui.select = function(items, _, callback)
	picked, choose = items, callback
end
vim.notify = function() end
vim.fn.executable = function()
	return 1
end
package.loaded["snacks.terminal"] = {
	get = function() end,
}
package.loaded["sidekick.config"] = {
	get_tool = function(name)
		return { name = name, cmd = { name } }
	end,
}
package.loaded["sidekick.cli.session"] = {
	setup = function()
		setup = true
	end,
}

local function session(name, dir)
	local state = {
		tool = {
			name = name,
			format = function(_, text)
				return require("sidekick.text").to_string(text)
			end,
		},
		session = { id = name .. "-test", cwd = dir },
		terminal = {
			toggle = function()
				table.insert(toggles, name)
			end,
			is_open = function()
				return false -- a hidden session is still an available destination
			end,
		},
	}
	function state.session:send(text)
		table.insert(messages, { name, text })
	end
	return state
end

package.loaded["sidekick.cli.state"] = {
	get = function(filter)
		assert(setup, "Sidekick session backends must be initialized first")
		return attached[filter.name] or {}
	end,
	attach = function(state)
		if state.session then
			return state
		end
		local dir = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.getcwd(0), ":p"))
		local created = session(state.tool.name, dir)
		attached[state.tool.name] = { created }
		return created
	end,
	detach = function(state)
		attached[state.tool.name] = nil
	end,
}

local ai = require("neotredis.ai")
local dir = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.getcwd(0), ":p"))
vim.api.nvim_buf_set_name(0, dir .. "/ai-fixture.lua")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "alpha", "beta", "gamma" })

ai.toggle("codex")
check(true, setup)
check(true, attached.codex ~= nil)
attached.copilot = { session("copilot", "/another-directory") }
ai.action("file")
check(4, #picked)
check("opencode", picked[1].tool.name)
check("antigravity", picked[4].tool.name)
choose(nil)
check({}, messages)

attached.copilot = { session("copilot", dir) }
attached.commandcode = { session("commandcode", dir) }
vim.keymap.set("x", "Q", function()
	ai.action("selection")
end)
vim.api.nvim_feedkeys("gg0vlQ", "mx", false)
check(2, #picked)
check("copilot", picked[1].tool.name)
check("commandcode", picked[2].tool.name)
-- Simulate leaving the editor and changing the selected content while the picker is open.
vim.api.nvim_buf_set_lines(0, 0, 1, false, { "changed" })
choose(picked[2])
check({ { "commandcode", "al\n" } }, messages)
vim.cmd("normal! \27")

ai.action("file")
attached.commandcode = { session("commandcode", dir) }
choose(picked[2])
check(1, #messages) -- A replacement session with the same ID must not receive the draft.

ai.send_codex("file")
check({ "codex", "@ai-fixture.lua\n" }, messages[2])
ai.toggle("codex")
check({ "codex" }, toggles)
attached.commandcode = nil
ai.action("resume")
check({ "copilot", "/resume" }, messages[3])
ai.action("detach")
check(nil, attached.copilot)
check(true, attached.codex ~= nil)
ai.action("diagnostics")
check(3, #picked)
print("AI routing passed")
