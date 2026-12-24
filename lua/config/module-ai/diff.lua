local M = {}

local pending_diffs = {}

local function write_lines_to_disk(abs_path, lines)
  local ok, err = pcall(vim.fn.writefile, lines, abs_path)
  if not ok then
    vim.notify("[ai] Erro ao gravar " .. abs_path .. ": " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  return true
end

function M.read_disk_lines(abs_path)
  if vim.fn.filereadable(abs_path) ~= 1 then
    return nil
  end
  return vim.fn.readfile(abs_path)
end

function M.lines_equal(a, b)
  if not a or not b or #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

--- Adiciona um diff pendente na fila de revisão (usado pelo batch assíncrono).
---@param entry { rel: string, abs_path: string, orig_buf?: integer, orig_lines: string[], proposed_lines: string[], ft?: string, on_accept?: fun(), on_rerun?: fun(lines: string[]) }
function M.enqueue(entry)
  for i, item in ipairs(pending_diffs) do
    if item.abs_path == entry.abs_path then
      pending_diffs[i] = entry
      return
    end
  end
  table.insert(pending_diffs, entry)
end

--- Retorna a quantidade de diffs pendentes na fila.
---@return integer
function M.pending_count()
  return #pending_diffs
end

--- Abre o diff editável lado a lado (esquerda: original, direita: proposta editável da IA).
---@param entry { rel: string, abs_path: string, orig_buf?: integer, orig_lines: string[], proposed_lines: string[], ft?: string, on_accept?: fun(), on_rerun?: fun(lines: string[]) }
function M.open(entry)
  local ft = entry.ft
  if (not ft or ft == "") and entry.orig_buf and vim.api.nvim_buf_is_valid(entry.orig_buf) then
    ft = vim.bo[entry.orig_buf].filetype
  end
  if not ft or ft == "" then
    ft = vim.filetype.match({ filename = entry.abs_path }) or ""
  end

  local return_win = vim.api.nvim_get_current_win()
  vim.cmd("tabnew")
  local tab_id = vim.api.nvim_get_current_tabpage()
  local left_win = vim.api.nvim_get_current_win()
  local orig_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(orig_buf, 0, -1, false, entry.orig_lines)
  vim.bo[orig_buf].filetype = ft
  vim.bo[orig_buf].buftype = "nofile"
  vim.bo[orig_buf].bufhidden = "wipe"
  vim.bo[orig_buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, orig_buf, "ai://original/" .. entry.rel)
  vim.api.nvim_win_set_buf(left_win, orig_buf)

  vim.cmd("rightbelow vsplit")
  local right_win = vim.api.nvim_get_current_win()
  local prop_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(prop_buf, 0, -1, false, entry.proposed_lines)
  vim.bo[prop_buf].filetype = ft
  vim.bo[prop_buf].buftype = "acwrite"
  vim.bo[prop_buf].bufhidden = "wipe"
  vim.bo[prop_buf].modifiable = true
  vim.bo[prop_buf].modified = false
  pcall(vim.api.nvim_buf_set_name, prop_buf, "ai://proposed/" .. entry.rel)
  vim.api.nvim_win_set_buf(right_win, prop_buf)

  vim.api.nvim_set_current_win(left_win)
  vim.cmd("diffthis")
  vim.api.nvim_set_current_win(right_win)
  vim.cmd("diffthis")
  pcall(vim.cmd, "normal! ]c")

  local closed = false
  local function close_diff()
    if closed then
      return
    end
    closed = true
    if vim.api.nvim_buf_is_valid(prop_buf) then
      vim.bo[prop_buf].modified = false
    end
    if vim.api.nvim_tabpage_is_valid(tab_id) and #vim.api.nvim_list_tabpages() > 1 then
      local cur = vim.api.nvim_get_current_tabpage()
      if cur == tab_id then
        vim.cmd("tabclose!")
      end
    end
    if vim.api.nvim_win_is_valid(return_win) then
      vim.api.nvim_set_current_win(return_win)
    end
  end

  local function remove_from_pending()
    for i, item in ipairs(pending_diffs) do
      if item.abs_path == entry.abs_path then
        table.remove(pending_diffs, i)
        break
      end
    end
  end

  local function accept()
    local final_lines = vim.api.nvim_buf_get_lines(prop_buf, 0, -1, false)
    if not write_lines_to_disk(entry.abs_path, final_lines) then
      return
    end
    remove_from_pending()
    close_diff()
    if entry.orig_buf and vim.api.nvim_buf_is_valid(entry.orig_buf) then
      vim.api.nvim_buf_call(entry.orig_buf, function()
        vim.cmd("silent! checktime")
      end)
    else
      vim.cmd("silent! checktime")
    end
    if entry.on_accept then
      entry.on_accept()
    end
    vim.notify("[ai] Aplicado: " .. entry.rel, vim.log.levels.INFO)
    if #pending_diffs > 0 then
      vim.notify(string.format("[ai] %d diff(s) restante(s) (:AiReview)", #pending_diffs), vim.log.levels.INFO)
    end
  end

  local function reject()
    remove_from_pending()
    close_diff()
    vim.notify("[ai] Descartado: " .. entry.rel, vim.log.levels.INFO)
  end

  local function rerun()
    if not entry.on_rerun then
      vim.notify("[ai] Re-execução indisponível neste diff", vim.log.levels.WARN)
      return
    end
    local edited_lines = vim.api.nvim_buf_get_lines(prop_buf, 0, -1, false)
    close_diff()
    entry.on_rerun(edited_lines)
  end

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = prop_buf,
    callback = function()
      accept()
    end,
  })

  for _, b in ipairs({ orig_buf, prop_buf }) do
    vim.keymap.set("n", "ga", accept, { buffer = b, nowait = true, desc = "AI Diff: aceitar e aplicar" })
    vim.keymap.set("n", "<leader>aa", accept, { buffer = b, nowait = true, desc = "AI Diff: aceitar e aplicar" })
    vim.keymap.set("n", "gx", reject, { buffer = b, nowait = true, desc = "AI Diff: rejeitar" })
    vim.keymap.set("n", "q", reject, { buffer = b, nowait = true, desc = "AI Diff: fechar/rejeitar" })
    vim.keymap.set("n", "gr", rerun, { buffer = b, nowait = true, desc = "AI Diff: re-executar @ai da proposta" })
  end

  vim.notify(
    string.format("[ai] Diff editável: %s  (ga / <leader>aa = aplicar · gx / q = rejeitar · gr = re-rodar @ai)", entry.rel),
    vim.log.levels.INFO
  )
end

--- Abre o próximo diff pendente (ou seletor se houver vários).
function M.review_next()
  if #pending_diffs == 0 then
    vim.notify("[ai] Nenhum diff pendente para revisar", vim.log.levels.INFO)
    return
  end
  if #pending_diffs == 1 then
    M.open(pending_diffs[1])
    return
  end
  vim.ui.select(pending_diffs, {
    prompt = string.format("Revisar diff da IA (%d pendentes):", #pending_diffs),
    format_item = function(item)
      return item.rel
    end,
  }, function(choice)
    if choice then
      M.open(choice)
    end
  end)
end

return M
