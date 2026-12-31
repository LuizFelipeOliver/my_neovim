return {
	{
		"nvim-telescope/telescope.nvim",
		version = "*",
		cmd = "Telescope",
		dependencies = {
			"nvim-lua/plenary.nvim",
			{ "nvim-telescope/telescope-fzf-native.nvim", build = "make" },
		},
		keys = {
			{ "<leader>fh", function() require("telescope.builtin").help_tags() end, desc = "Help tags" },
			{ "<leader>fk", function() require("telescope.builtin").keymaps() end, desc = "Keymaps" },
			{ "<leader>fd", function() require("telescope.builtin").find_files() end, desc = "Find files" },
			{ "<leader>fb", function() require("telescope.builtin").buffers({ sort_mru = true, ignore_current_buffer = true }) end, desc = "Buffers" },
			{ "<leader>ve", function() require("telescope.builtin").find_files({ cwd = vim.fn.stdpath("config") }) end, desc = "Neovim config files" },
			{ "<leader>Gf", function() require("telescope.builtin").git_files() end, desc = "Git files" },
			{ "<leader>Gb", function() require("telescope.builtin").git_branches() end, desc = "Git branches" },
			{ "<leader>fg", function() require("config.telescope.multigrep").live_multigrep() end, desc = "Live multigrep" },
		},
		config = function()
			require("telescope").setup({
				defaults = {
					layout_strategy = "horizontal",
					layout_config = {
						prompt_position = "top",
						width = 0.82,
						height = 0.78,
						preview_width = 0.55,
					},
					sorting_strategy = "ascending",
				},
				extensions = {
					fzf = {},
				},
			})
			require("telescope").load_extension("fzf")
			-- LSP (gd/gr/gi/gt/gD): nativo vim.lsp.buf + ui2, sem override aqui
		end,
	},
}
