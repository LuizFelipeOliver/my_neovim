vim.g.mapleader = " "
vim.g.maplocalleader = " "

require("config.lazy")
require("config.lsp")
require("config.notes")
require("config.browser")
require("config.autocomplete")
require("config.module-ai")
require("vim._core.ui2").enable()

vim.keymap.set("n", "<leader>vs", "<cmd>source %<CR>", { desc = "Source current file" })
vim.keymap.set("n", "<leader>vx", ":.lua<CR>", { desc = "Execute Lua line" })
vim.keymap.set("v", "<leader>vx", ":lua<CR>", { desc = "Execute Lua selection" })

vim.opt.shiftwidth = 4
vim.opt.tabstop = 4
vim.opt.softtabstop = 4
vim.opt.expandtab = true
vim.opt.clipboard = "unnamedplus"
vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.scrolloff = 999
vim.opt.cmdheight = 1
vim.opt.fillchars = { eob = " " }
vim.opt.list = true
vim.opt.winborder = "rounded"

vim.opt.wrap = false
vim.opt.sidescroll = 5
vim.opt.sidescrolloff = 5
vim.opt.autoread = true

vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter" }, {
	command = "silent! checktime",
})

local ai_ns = vim.api.nvim_create_namespace("ai_edits")
vim.api.nvim_create_user_command("AiClear", function()
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(buf) then
			vim.api.nvim_buf_clear_namespace(buf, ai_ns, 0, -1)
		end
	end
end, { desc = "Limpar highlights de edições da IA" })

local undodir = vim.fn.stdpath("state") .. "/undo"
vim.fn.mkdir(undodir, "p")
vim.opt.undodir = undodir
vim.opt.undofile = true
vim.opt.undolevels = 10000
vim.opt.undoreload = 10000

vim.api.nvim_create_autocmd("BufWritePre", {
	pattern = "*",
	command = [[%s/\s\+$//e]],
})

vim.api.nvim_create_autocmd("TextYankPost", {
	desc = "Highlight when yanking (copying) text",
	group = vim.api.nvim_create_augroup("kickstart-highlight-yank", { clear = true }),
	callback = function()
		vim.highlight.on_yank()
	end,
})
