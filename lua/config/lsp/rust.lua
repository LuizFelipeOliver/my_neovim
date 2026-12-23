--- Configuração do servidor LSP rust_analyzer para desenvolvimento em Rust.
---@type vim.lsp.Config
local config = {
	cmd = { "rust-analyzer" },
	filetypes = { "rust" },
	root_markers = { "Cargo.toml", "rust-project.json", ".git" },
	capabilities = {
		experimental = {
			serverStatusNotification = true,
		},
	},
	--- Propaga settings["rust-analyzer"] em initializationOptions na inicialização.
	---@param init_params lsp.InitializeParams
	---@param cfg vim.lsp.ClientConfig
	before_init = function(init_params, cfg)
		if cfg.settings and cfg.settings["rust-analyzer"] then
			init_params.initializationOptions = cfg.settings["rust-analyzer"]
		end
	end,
	settings = {
		["rust-analyzer"] = {
			cargo = {
				allTargets = true,
				autoreload = true,
				features = "all",
				buildScripts = {
					enable = true,
				},
			},
			checkOnSave = true,
			check = {
				allTargets = true,
				command = "clippy",
				extraArgs = { "--no-deps" },
			},
			completion = {
				autoimport = { enable = true },
				postfix = { enable = true },
			},
			diagnostics = {
				enable = true,
			},
			files = {
				exclude = {
					".direnv",
					".git",
					".github",
					".gitlab",
					"bin",
					"node_modules",
					"target",
					"venv",
					".venv",
				},
			},
			imports = {
				granularity = {
					group = "module",
				},
				prefix = "self",
			},
			inlayHints = {
				bindingModeHints = { enable = false },
				chainingHints = { enable = true },
				closingBraceHints = { enable = true, minLines = 25 },
				closureReturnTypeHints = { enable = "with_block" },
				lifetimeElisionHints = { enable = "skip_trivial", useParameterNames = true },
				maxLength = 25,
				parameterHints = { enable = true },
				reborrowHints = { enable = "never" },
				renderColons = true,
				typeHints = {
					enable = true,
					hideClosureInitialization = false,
					hideNamedConstructor = false,
				},
			},
			lens = {
				enable = true,
			},
			procMacro = {
				enable = true,
				attributes = { enable = true },
			},
		},
	},
}

vim.lsp.config("rust-analyzer", config)
