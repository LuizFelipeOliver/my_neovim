return {
	{
		"mason-org/mason.nvim",
		cmd = { "Mason", "MasonInstall", "MasonUpdate", "MasonUninstall", "MasonLog" },
		init = function()
			local mason_bin = vim.fn.stdpath("data") .. "/mason/bin"
			if not (vim.env.PATH or ""):find(mason_bin, 1, true) then
				vim.env.PATH = mason_bin .. ":" .. (vim.env.PATH or "")
			end
		end,
		opts = {
			ui = {
				icons = {
					package_installed = "✓",
					package_pending = "➜",
					package_uninstalled = "✗",
				},
			},
		},
	},
}
