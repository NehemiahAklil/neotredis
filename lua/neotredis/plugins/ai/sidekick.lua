local function toggle(name)
	return function()
		require("neotredis.ai").toggle(name)
	end
end

local function action(name)
	return function()
		require("neotredis.ai").action(name)
	end
end

local function send_codex(context)
	return function()
		require("neotredis.ai").send_codex(context)
	end
end

local function focus(name)
	return function()
		require("sidekick.cli").focus({ name = name })
	end
end

return {
	{
		"folke/sidekick.nvim",
		dependencies = { "folke/snacks.nvim" },
		opts = {
			-- Next Edit Suggestions need a separately configured Copilot LSP.
			nes = { enabled = false },
			copilot = { status = { enabled = false } },
			cli = {
				watch = true,
				win = {
					layout = "right",
					config = function(terminal)
						local columns = vim.o.columns
						terminal.opts.split.width = math.max(80, math.floor(columns * 0.35))
						if terminal.tool.name == "codex" and columns < 120 then
							terminal.opts.layout = "bottom"
							terminal.opts.split.width = 0
							terminal.opts.split.height = 0.35
						elseif terminal.tool.name == "codex" then
							terminal.opts.split.width = 0.35
						end
					end,
					keys = { hide_ctrl_dot = false }, -- OpenCode owns this chord.
				},
				tools = {
					commandcode = {
						cmd = { "cmd" },
						is_proc = "\\<cmd\\>\\|command-code",
						url = "https://commandcode.ai",
					},
				},
				picker = "snacks",
			},
		},
		keys = {
			{ "<leader>cx", toggle("codex"), desc = "Toggle Codex" },
			{ "<leader>cS", send_codex("selection"), mode = "x", desc = "Draft selection in Codex" },
			{ "<leader>cB", send_codex("file"), desc = "Draft file reference in Codex" },
			{ "<leader>ao", toggle("opencode"), desc = "Toggle OpenCode" },
			{ "<leader>ap", toggle("copilot"), desc = "Toggle Copilot CLI" },
			{ "<leader>am", toggle("commandcode"), desc = "Toggle Command Code CLI" },
			{ "<leader>ag", toggle("antigravity"), desc = "Toggle Antigravity" },
			{ "<leader>aa", action("toggle"), desc = "Toggle AI session" },
			{ "<leader>as", action("selection"), mode = { "n", "x" }, desc = "Send selection or line to AI" },
			{ "<leader>ab", action("file"), desc = "Send file reference to AI" },
			{ "<leader>ae", action("diagnostics"), desc = "Send diagnostics to AI" },
			{ "<leader>ar", action("resume"), desc = "Draft AI resume command" },
			{ "<leader>a/", action("prompt"), mode = { "n", "x" }, desc = "Choose AI prompt" },
			{ "<leader>ad", action("detach"), desc = "Detach AI session" },
			{ "<A-k>", focus("copilot"), mode = { "n", "x", "i", "t" }, desc = "Switch focus to/from Copilot CLI" },
			{
				"<A-K>",
				focus("commandcode"),
				mode = { "n", "x", "i", "t" },
				desc = "Switch focus to/from Command Code CLI",
			},
		},
		config = function(_, opts)
			require("sidekick").setup(opts)
			local ok, wk = pcall(require, "which-key")
			if ok then
				wk.add({
					{ "<leader>a", group = "AI tools", mode = { "n", "x" } },
					{ "<leader>c", group = "Claude and Codex", mode = { "n", "x" } },
				})
			end
		end,
	},
	{
		"folke/snacks.nvim",
		optional = true,
		opts = {
			picker = {
				actions = {
					sidekick_send = function(...)
						return require("sidekick.cli.picker.snacks").send(...)
					end,
				},
				win = {
					input = {
						keys = {
							["<a-s>"] = { "sidekick_send", mode = { "n", "i" } },
						},
					},
				},
			},
		},
	},
}
