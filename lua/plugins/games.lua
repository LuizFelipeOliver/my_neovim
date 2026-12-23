return {
	{
		"ThePrimeagen/vim-be-good",
		cmd = "VimBeGood",
	},
	{
		"maelwalser/speed-motion.nvim",
		cmd = { "SpeedMotion", "SlowMotion" },
	},
	{
		"m4xshen/hardtime.nvim",
		lazy = false,
		dependencies = { "MunifTanjim/nui.nvim" },
		opts = {
			enabled = true,
		},
	},
}
