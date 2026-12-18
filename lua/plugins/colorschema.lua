return {
	"dchinmay2/alabaster.nvim",
	lazy = false,
	priority = 1000,
	config = function()
		vim.o.background = "dark"
		vim.cmd.colorscheme("alabaster")
	end,
}
