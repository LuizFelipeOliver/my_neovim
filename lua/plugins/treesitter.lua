return {
	{
		"nvim-treesitter/nvim-treesitter",
		event = { "BufReadPost", "BufNewFile" },
		cmd = { "TSUpdate", "TSInstall" },
		build = ":TSUpdate",
		init = function()
			vim.api.nvim_create_autocmd("FileType", {
				callback = function()
					pcall(vim.treesitter.start)
				end,
			})
		end,
		config = function()
			require("nvim-treesitter").setup({
				ensure_installed = {
					"lua",
					"query",
					"markdown",
					"markdown_inline",
					"bash",
					"json",
					"javascript",
					"typescript",
					"tsx",
					"go",
					"rust",
					"php",
					"c",
					"cpp",
				},
			})
		end,
	},
}
