local lint = require("lint")

require("config.linter.go")
require("config.linter.javascript")
require("config.linter.php")

vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
	group = vim.api.nvim_create_augroup("NvimLint", { clear = true }),
	callback = function()
		if not vim.bo.modifiable or vim.bo.buftype ~= "" then
			return
		end
		lint.try_lint(nil, {
			ignore_errors = true,
			filter = function(linter)
				local cmd = type(linter.cmd) == "function" and linter.cmd() or linter.cmd
				return type(cmd) == "string" and vim.fn.executable(cmd) == 1
			end,
		})
	end,
})
