local M = {}

local tools = {
	{
		name = "opencode",
		label = "OpenCode",
		cmd = { "opencode", "--port" },
		width = 0.35,
		enter = false,
		resume = "/sessions",
	},
	{ name = "copilot", label = "Copilot", resume = "/resume" },
	{ name = "commandcode", label = "Command Code", resume = "/resume" },
	{ name = "antigravity", label = "Antigravity", cmd = { "agy" }, width = 0.30, references_only = true },
}
local by_name = { codex = { name = "codex", label = "Codex" } }
for _, tool in ipairs(tools) do
	by_name[tool.name] = tool
end

local function cwd()
	return vim.fs.normalize(vim.fn.fnamemodify(vim.fn.getcwd(0), ":p"))
end

local function terminal_options(tool, dir, create)
	return {
		cwd = dir,
		create = create,
		count = 1,
		win = { position = "right", width = tool.width, enter = tool.enter },
	}
end

local function snacks_terminal(tool, dir, create)
	return require("snacks.terminal").get(tool.cmd, terminal_options(tool, dir, create))
end

local function running(job)
	return job and job > 0 and vim.fn.jobwait({ job }, 0)[1] == -1
end

local function close_terminal(term)
	if not (term and term:buf_valid()) then
		return
	end
	local job = vim.bo[term.buf].channel
	if running(job) then
		-- Snacks otherwise reports the deliberate job stop as a failed CLI
		-- invocation. Wait for the PTY before wiping a buffer with queued input.
		if term.augroup then
			vim.api.nvim_clear_autocmds({ group = term.augroup, buffer = term.buf, event = "TermClose" })
		end
		vim.fn.jobstop(job)
		if vim.fn.jobwait({ job }, 1000)[1] == -1 then
			vim.notify("AI terminal is still stopping", vim.log.levels.WARN)
			return
		end
	end
	term:close()
end

-- Used by the OpenCode plugin's own commands as well as the shared AI keys.
-- A single terminal identity lets either entry point find the same session.
function M.terminal(name, action)
	local tool = assert(by_name[name])
	local dir = cwd()
	if action == "toggle" then
		require("snacks.terminal").toggle(tool.cmd, terminal_options(tool, dir))
	elseif action == "start" then
		return snacks_terminal(tool, dir, true)
	else
		close_terminal(snacks_terminal(tool, dir, false))
	end
end

local function installed(tool)
	local cmd = tool.cmd or require("sidekick.config").get_tool(tool.name).cmd
	return vim.fn.executable(cmd[1]) == 1
end

local function targets(tool, dir)
	local matches = {}
	if tool.cmd then
		local terminal = snacks_terminal(tool, dir, false)
		local job = terminal and terminal:buf_valid() and vim.bo[terminal.buf].channel
		if running(job) then
			matches[1] = { tool = tool, terminal = terminal }
		end
	else
		require("sidekick.cli.session").setup()
		for _, state in ipairs(require("sidekick.cli.state").get({ name = tool.name, attached = true })) do
			if state.session.cwd == dir then
				table.insert(matches, { tool = tool, state = state })
			end
		end
	end
	return matches
end

local function choose(items, prompt, always_ask, callback)
	if #items == 0 then
		vim.notify("No available AI destination for this action", vim.log.levels.WARN)
	elseif #items == 1 and not always_ask then
		callback(items[1])
	else
		vim.ui.select(items, {
			prompt = prompt,
			format_item = function(item)
				local session = item.state and item.state.session
				return session and ("%s (%s)"):format(item.tool.label, session.id) or item.tool.label
			end,
		}, function(item)
			if item then
				callback(item)
			end
		end)
	end
end

local function supports(tool, action)
	if action == "resume" then
		return tool.resume ~= nil
	end
	return not tool.references_only or (action ~= "diagnostics" and action ~= "prompt")
end

local function plain_text(text)
	return (text:gsub("[%z\1-\8\11-\31\127]", function(byte)
		return ("\\x%02X"):format(byte:byte())
	end))
end

local function as_text(text)
	return require("sidekick.text").to_text(plain_text(text))
end

local function capture(action, dir)
	local ctx = {
		buf = vim.api.nvim_get_current_buf(),
		row = vim.fn.line("."),
		col = vim.fn.col("."),
		cwd = dir,
	}
	local mode = vim.fn.mode()
	local visual = mode == "v" or mode == "V" or mode == "\22"
	local buf = ctx.buf
	local path = vim.api.nvim_buf_get_name(buf)
	local payload = {}
	if action == "selection" then
		local first, last = vim.fn.getpos("v"), vim.fn.getpos(".")
		local lines = visual
				and vim.fn.getregion(first, last, { type = mode, exclusive = vim.o.selection == "exclusive" })
			or { vim.api.nvim_get_current_line() }
		payload.text = as_text(table.concat(lines, "\n"))
		payload.first = visual and math.min(first[2], last[2]) or ctx.row
		payload.last = visual and math.max(first[2], last[2]) or ctx.row
	elseif action == "file" then
		if path ~= "" and vim.bo[buf].buftype == "" then
			local location = require("sidekick.cli.context.location").get({ name = path, cwd = dir }, { kind = "file" })
			payload.text = as_text(require("sidekick.text").to_string(location))
			payload.first, payload.last = 1, vim.api.nvim_buf_line_count(buf)
		end
	elseif action == "diagnostics" then
		local diagnostics = require("sidekick.cli.context.diagnostics").get(ctx)
		if diagnostics then
			payload.text = as_text(require("sidekick.text").to_string(diagnostics))
		end
	end
	if path ~= "" and vim.bo[buf].buftype == "" and payload.first then
		local relative = vim.fs.relpath(ctx.cwd, path) or path
		local lines = payload.first == payload.last and tostring(payload.first)
			or ("%d-%d"):format(payload.first, payload.last)
		payload.reference = ("@%s lines:[%s]"):format(plain_text(relative:gsub("[\r\n]", " ")), lines)
	end
	return payload
end

local function act(item, action, dir, payload)
	local tool = item.tool
	-- Resolve IDs again after a picker. A stopped session is never replaced by
	-- another session simply because it is now the only active one.
	if item.state or item.terminal then
		local live = vim.iter(targets(tool, dir)):find(function(candidate)
			return item.terminal and candidate.terminal == item.terminal
				or item.state
					and candidate.state
					and (candidate.state.session == item.state.session or candidate.state.terminal ~= nil and candidate.state.terminal == item.state.terminal)
		end)
		if not live then
			vim.notify(tool.label .. " session ended before the action completed", vim.log.levels.WARN)
			return
		end
		item = live
	end
	if cwd() ~= dir then
		vim.notify("Working directory changed while picking an AI destination", vim.log.levels.WARN)
		return
	end

	if tool.cmd then
		if action == "toggle" then
			return M.terminal(tool.name, "toggle")
		elseif action == "detach" then
			return close_terminal(item.terminal)
		end
		local message
		if tool.references_only then
			message = payload.reference
		elseif action == "resume" then
			message = tool.resume
		elseif payload.text then
			message = require("sidekick.text").to_string(payload.text)
		end
		if not message or message == "" then
			vim.notify("No context to send to " .. tool.label, vim.log.levels.WARN)
			return
		end
		local term = item.terminal or snacks_terminal(tool, dir, true)
		term:show():focus()
		local job = vim.bo[term.buf].channel
		if job > 0 then
			vim.api.nvim_chan_send(job, "\27[200~" .. message .. "\27[201~" .. (tool.references_only and "\r" or ""))
			vim.cmd.startinsert()
		end
		return
	end

	local state_api = require("sidekick.cli.state")
	if action == "detach" then
		state_api.detach(item.state)
	elseif action == "toggle" and item.state and item.state.terminal then
		local term = item.state.terminal
		term:toggle()
		if term:is_open() then
			term:focus()
		end
	elseif action == "toggle" then
		state_api.attach(item.state or { tool = require("sidekick.config").get_tool(tool.name) }, { show = true })
	else
		local text = action == "resume" and as_text(tool.resume) or payload.text
		if not text or #text == 0 then
			vim.notify("No context to send to " .. tool.label, vim.log.levels.WARN)
			return
		end
		local state =
			state_api.attach(item.state or { tool = require("sidekick.config").get_tool(tool.name) }, { show = true })
		-- Sidekick's public send would resolve destinations again. Use the
		-- already attached session so this draft stays bound to the selection.
		state.session:send(state.tool:format(text) .. (action == "resume" and "" or "\n"))
	end
end

local function with_target(tool, action, dir, payload)
	local items = targets(tool, dir)
	if #items == 0 and installed(tool) then
		items[1] = { tool = tool }
	end
	choose(items, "Choose " .. tool.label .. " session", false, function(item)
		act(item, action, dir, payload)
	end)
end

function M.toggle(name)
	local tool = assert(by_name[name])
	with_target(tool, "toggle", cwd(), {})
end

function M.send_codex(action)
	local dir = cwd()
	with_target(by_name.codex, action, dir, capture(action, dir))
end

local function squad(action, dir, payload)
	local running, available = {}, {}
	for _, tool in ipairs(tools) do
		if supports(tool, action) then
			vim.list_extend(running, targets(tool, dir))
			if action ~= "detach" and installed(tool) then
				table.insert(available, { tool = tool })
			end
		end
	end
	local has_running = #running > 0
	choose(has_running and running or available, "Choose AI destination", not has_running, function(item)
		act(item, action, dir, payload)
	end)
end

function M.action(action)
	local dir = cwd()
	if action == "prompt" then
		-- Sidekick renders its presets from the editor before it opens its
		-- prompt picker. The destination picker receives that frozen draft.
		vim.w.sidekick_visit = vim.uv.hrtime()
		require("sidekick.cli").prompt(function(rendered)
			if rendered then
				squad(action, dir, { text = as_text(rendered) })
			end
		end)
	else
		squad(action, dir, capture(action, dir))
	end
end

return M
