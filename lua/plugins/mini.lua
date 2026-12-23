return {
  {
    "echasnovski/mini.nvim",
    lazy = false,
    priority = 1000,
    config = function()
      require("mini.icons").setup()
      MiniIcons.mock_nvim_web_devicons()
      local statusline = require("mini.statusline")
      statusline.setup({
        use_icons = true,
        content = {
          active = function()
            local mode, mode_hl = statusline.section_mode({ trunc_width = 120 })
            local git           = statusline.section_git({ trunc_width = 40 })
            local diff          = statusline.section_diff({ trunc_width = 75 })
            local diagnostics   = statusline.section_diagnostics({ trunc_width = 75 })
            local lsp           = statusline.section_lsp({ trunc_width = 75 })
            local filename      = statusline.section_filename({ trunc_width = 140 })
            local fileinfo      = statusline.section_fileinfo({ trunc_width = 120 })
            local location      = statusline.section_location({ trunc_width = 75 })
            local search        = statusline.section_searchcount({ trunc_width = 75 })
            local ok_ai, ai     = pcall(require, "config.module-ai")
            local ai_str, ai_busy = "", false
            if ok_ai and ai.statusline then
              ai_str, ai_busy = ai.statusline()
            end

            local groups = {
              { hl = mode_hl,                  strings = { mode } },
              { hl = "MiniStatuslineDevinfo",  strings = { git, diff, diagnostics, lsp } },
              "%<",
              { hl = "MiniStatuslineFilename", strings = { filename } },
              "%=",
            }
            if ai_str ~= "" then
              table.insert(groups, { hl = ai_busy and "AiStatusBusy" or "MiniStatuslineFileinfo", strings = { ai_str } })
            end
            table.insert(groups, { hl = "MiniStatuslineFileinfo", strings = { fileinfo } })
            table.insert(groups, { hl = mode_hl,                  strings = { search, location } })
            return statusline.combine_groups(groups)
          end,
        },
      })
      require("mini.tabline").setup()
      require("mini.pairs").setup()
      require("mini.surround").setup({
        mappings = {
          add = "ys",
          delete = "ds",
          replace = "cs",
          find = "gsf",
          find_left = "gsF",
          highlight = "gsh",
          update_n_lines = "gsn",
        },
      })
      require("mini.indentscope").setup({
        symbol = "│",
      })
      require("mini.notify").setup()
      -- snippets: nativo vim.snippet (0.11+), sem mini.snippets

      local function setup_ai_tag_hl()
        if vim.o.background == "light" then
          vim.api.nvim_set_hl(0, "AiTag", { fg = "#325cc0" })
          vim.api.nvim_set_hl(0, "AiErrTag", { fg = "#aa3731" })
          vim.api.nvim_set_hl(0, "AiTestTag", { fg = "#448c27" })
          vim.api.nvim_set_hl(0, "AiStatusBusy", { fg = "#f7f7f7", bg = "#cb9000" })
        else
          vim.api.nvim_set_hl(0, "AiTag", { fg = "#cd974b" })
          vim.api.nvim_set_hl(0, "AiErrTag", { fg = "#d13e23" })
          vim.api.nvim_set_hl(0, "AiTestTag", { fg = "#95cb82" })
          vim.api.nvim_set_hl(0, "AiStatusBusy", { fg = "#0e1415", bg = "#cd974b" })
        end
      end
      setup_ai_tag_hl()
      vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("ModuleAiTagHighlights", { clear = true }),
        callback = setup_ai_tag_hl,
      })

      local hipatterns = require("mini.hipatterns")
      hipatterns.setup({
        highlighters = {
          hex_color = hipatterns.gen_highlighter.hex_color(),
          ai_tag = { pattern = "@ai%f[%W]", group = "AiTag" },
          ai_err_tag = { pattern = "@err%f[%W]", group = "AiErrTag" },
          ai_test_tag = { pattern = "@test%f[%W]", group = "AiTestTag" },
        },
      })

      vim.keymap.set("n", "<space>bc", "<cmd>bdelete<cr>", { desc = "Buffer close" })
      vim.keymap.set("n", "<space>bo", "<cmd>%bd|e#|bd#<cr>", { desc = "Close others" })
      vim.keymap.set("n", "<S-h>", "<cmd>bprevious<cr>", { desc = "Buffer previous" })
      vim.keymap.set("n", "<S-l>", "<cmd>bnext<cr>", { desc = "Buffer next" })
    end,
  },
}
