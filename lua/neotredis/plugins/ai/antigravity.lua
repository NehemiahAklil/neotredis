return {
	"folke/snacks.nvim",
	init = function()
		vim.api.nvim_create_user_command("Antigravity", function()
			require("neotredis.ai").toggle("antigravity")
		end, { desc = "Toggle Antigravity" })
	end,
}
