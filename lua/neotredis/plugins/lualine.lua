-- Defined once and reused in both `sections` (focused window) and
-- `inactive_sections` (unfocused windows) -- lualine renders those from two
-- separate tables. Putting the profile and usage in both keeps them visible
-- when focus moves between an editor and an AI terminal.
local claude_usage_component = {
	function()
		return require("neotredis.claude_usage").statusline()
	end,
	color = function()
		return require("neotredis.claude_usage").color()
	end,
}

return {
	"nvim-lualine/lualine.nvim",
	dependencies = { "nvim-tree/nvim-web-devicons" },
	opts = {
		options = {
			theme = "ayu",
			section_separators = { left = "", right = "" },
			component_separators = { left = "", right = "" },
		},
		sections = {
			lualine_c = {
				{
					"filename",
					path = 1,
				},
			},
			lualine_x = { claude_usage_component },
		},
		inactive_sections = {
			lualine_c = { "filename" },
			lualine_x = { "location", claude_usage_component },
		},
	},
}
