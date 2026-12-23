---@type vim.lsp.Config
return {
	cmd = { "vtsls", "--stdio" },
	filetypes = {
		"javascript",
		"javascriptreact",
		"typescript",
		"typescriptreact",
	},
	root_markers = {
		{ "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock" },
		{ "tsconfig.json", "jsconfig.json", "package.json" },
		{ ".git" },
	},
	init_options = {
		hostInfo = "neovim",
	},
	settings = {
		typescript = {
			suggest = {
				completeFunctionCalls = true,
			},
		},
		javascript = {
			suggest = {
				completeFunctionCalls = true,
			},
		},
		tsserver = {
			format = {
				enable = true,
			},
		},
	},
}
