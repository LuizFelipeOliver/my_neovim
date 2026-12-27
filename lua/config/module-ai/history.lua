local file_nav = require("config.ui.file_nav")

local M = {}

local MAX_ENTRIES = 10
local entries = {}

---@class AiHistoryEntry
---@field kind "qf"|"answer"
---@field title string
---@field root? string
---@field items? table[] Itens de quickfix (`kind = "qf"`)
---@field text? string Resposta Markdown (`kind = "answer"`)
---@field time? string

--- Registra um resultado (quickfix ou resposta) no ring-buffer em memória.
---@param entry AiHistoryEntry
function M.push(entry)
  entry.time = os.date("%H:%M:%S")
  table.insert(entries, 1, entry)
  while #entries > MAX_ENTRIES do
    table.remove(entries)
  end
end

local function open_answer(entry)
  local origin_win = vim.api.nvim_get_current_win()
  vim.cmd("botright vsplit")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_win_set_buf(win, buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(entry.text or "", "\n", { plain = true }))
  vim.bo[buf].modifiable = false
  vim.wo[win].wrap = true
  file_nav.setup_markdown(buf, win, { target_win = origin_win, root = entry.root })
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, nowait = true })
end

--- Reabre um resultado recente (0 tokens): quickfix ou resposta Markdown com links clicáveis.
function M.open()
  if #entries == 0 then
    vim.notify("[ai] Histórico vazio", vim.log.levels.INFO)
    return
  end
  vim.ui.select(entries, {
    prompt = "Histórico AI:",
    format_item = function(e)
      local size = e.kind == "qf" and (#(e.items or {}) .. " loc") or "md"
      return string.format("%s [%s · %s] %s", e.time, e.kind, size, e.title)
    end,
  }, function(choice)
    if not choice then
      return
    end
    if choice.kind == "qf" then
      vim.fn.setqflist({}, " ", { title = choice.title, items = choice.items })
      vim.cmd("copen")
    else
      open_answer(choice)
    end
  end)
end

return M
