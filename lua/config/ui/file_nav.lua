local M = {}

local function markdown_link_at(line, col_1)
  local init = 1
  while true do
    local s, e, raw = line:find("%[[^%]]*%]%(([^%)]+)%)", init)
    if not s then
      return nil
    end
    if col_1 >= s and col_1 <= e then
      local target = vim.trim(raw)
      return target:match("^<([^>]+)>$") or target:match("^(%S+)")
    end
    init = e + 1
  end
end

local function parse_link_target(target, root)
  if type(target) ~= "string" or target == "" then
    return nil
  end
  if target:match("^https?://") then
    return { url = target }
  end

  local raw = target
  if raw:match("^file://") then
    raw = raw:gsub("^file://", ""):gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  end

  local path, lnum = raw:match("^(.-)#L(%d+)%-L?%d+$")
  local col
  if not path then
    path, lnum = raw:match("^(.-)#L(%d+)$")
  end
  if not path then
    path, lnum, col = raw:match("^(.-):(%d+):(%d+)$")
  end
  if not path then
    path, lnum = raw:match("^(.-):(%d+)$")
  end
  path = path or raw
  if path == "" then
    return nil
  end

  if vim.startswith(path, "~") then
    path = vim.fn.expand(path)
  elseif not vim.startswith(path, "/") then
    path = vim.fs.joinpath(root or vim.fn.getcwd(), path)
  end

  return {
    path = vim.fs.normalize(path),
    lnum = tonumber(lnum),
    col = tonumber(col),
  }
end

local function resolve_target_win(preferred)
  if preferred and vim.api.nvim_win_is_valid(preferred) and vim.api.nvim_win_get_config(preferred).relative == "" then
    return preferred
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(w).relative == "" then
      return w
    end
  end
  return nil
end

local function strip_reason_suffix(line)
  local before = line:match("^(.-)%s+|%s+.*$")
    or line:match("^(.-)%s+—%s+.*$")
    or line:match("^(.-)%s+%-%s+.*$")
  return vim.trim(before or line)
end

local function split_target_and_reason(line)
  local target, reason = line:match("^(.-)%s+|%s+(.*)$")
  if not target then
    target, reason = line:match("^(.-)%s+—%s+(.*)$")
  end
  if not target then
    target, reason = line:match("^(.-)%s+%-%s+(.*)$")
  end
  if target then
    return vim.trim(target), vim.trim(reason)
  end
  return vim.trim(line), nil
end

--- Extrai o primeiro caminho/link válido da resposta textual da IA.
---@param text? string
---@return string?
function M.extract_target(text)
  for line in (text or ""):gmatch("[^\r\n]+") do
    local link = line:match("%[[^%]]*%]%(([^%)]+)%)")
    if link then
      local target = vim.trim(link):match("^<([^>]+)>$") or vim.trim(link):match("^(%S+)")
      if target and target ~= "" then
        return target
      end
    end
    local clean = strip_reason_suffix(vim.trim(line):gsub("^%d+[%.%)]%s+", ""):gsub("^[-*]%s+", ""))
    clean = clean:gsub("^[`'\"]+", ""):gsub("[`'\"]+$", "")
    if clean ~= "" and not clean:match("^```") then
      return clean
    end
  end
  return nil
end

--- Extrai de 1 a N alvos existentes em disco a partir da resposta da IA (`caminho[:linha] | motivo`).
---@param text? string
---@param root? string
---@return { raw: string, path: string, lnum?: integer, col?: integer, desc?: string }[]
function M.extract_targets(text, root)
  local results = {}
  local seen = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" and not trimmed:match("^```") then
      trimmed = trimmed:gsub("^%d+[%.%)]%s+", ""):gsub("^[-*]%s+", "")
      local raw_part, reason = split_target_and_reason(trimmed)
      local link = raw_part:match("%[[^%]]*%]%(([^%)]+)%)")
      if link then
        raw_part = vim.trim(link):match("^<([^>]+)>$") or vim.trim(link):match("^(%S+)") or raw_part
      end
      raw_part = raw_part:gsub("^[`'\"]+", ""):gsub("[`'\"]+$", "")
      local parsed = parse_link_target(raw_part, root)
      if parsed and parsed.path and vim.uv.fs_stat(parsed.path) and not seen[parsed.path] then
        seen[parsed.path] = true
        table.insert(results, {
          raw = raw_part,
          path = parsed.path,
          lnum = parsed.lnum,
          col = parsed.col,
          desc = reason,
        })
      end
    end
  end
  return results
end

--- Abre URL ou arquivo local (com `:linha` / `#Llinha`) na janela principal do editor.
---@param target string
---@param opts? { target_win?: integer, on_open?: fun(), root?: string }
---@return boolean opened
function M.open(target, opts)
  opts = opts or {}
  local parsed = parse_link_target(target, opts.root)
  if not parsed then
    return false
  end
  if parsed.url then
    vim.ui.open(parsed.url)
    return true
  end
  if not parsed.path or not vim.uv.fs_stat(parsed.path) then
    vim.notify("[ai] Arquivo não encontrado: " .. tostring(parsed.path), vim.log.levels.WARN)
    return false
  end

  if opts.on_open then
    opts.on_open()
  end

  local win = resolve_target_win(opts.target_win)
  if win then
    vim.api.nvim_set_current_win(win)
  end
  pcall(vim.cmd, "normal! m'")

  local from_fname = (vim.uri and vim.uri.from_fname) or vim.uri_from_fname
  local ok = vim.lsp.util.show_document({
    uri = from_fname(parsed.path),
  }, "utf-8", { reuse_win = true, focus = true })

  if ok and parsed.lnum then
    local max_line = vim.api.nvim_buf_line_count(0)
    local lnum = math.max(1, math.min(parsed.lnum, max_line))
    local col = math.max(0, (parsed.col or 1) - 1)
    vim.api.nvim_win_set_cursor(0, { lnum, col })
    vim.cmd("normal! zvzz")
  end
  return ok
end

--- Habilita conceal Markdown e links clicáveis (`gx`, `gf`, `<LeftMouse>`) no buffer/janela.
---@param buf integer
---@param win integer
---@param opts? { target_win?: integer, on_open?: fun(), root?: string }
function M.setup_markdown(buf, win, opts)
  opts = opts or {}
  vim.bo[buf].filetype = "markdown"
  vim.wo[win].conceallevel = 2
  vim.wo[win].concealcursor = "nc"

  local function open_at_cursor()
    local pos = vim.api.nvim_win_get_cursor(win)
    local line = vim.api.nvim_buf_get_lines(buf, pos[1] - 1, pos[1], false)[1] or ""
    local target = markdown_link_at(line, pos[2] + 1)
    return target ~= nil and M.open(target, opts)
  end

  vim.keymap.set("n", "gx", open_at_cursor, { buffer = buf, nowait = true, desc = "Abrir link Markdown" })
  vim.keymap.set("n", "gf", function()
    if not open_at_cursor() then
      vim.cmd("normal! gf")
    end
  end, { buffer = buf, nowait = true, desc = "Ir para arquivo do link Markdown" })
  vim.keymap.set("n", "<LeftMouse>", function()
    local pos = vim.fn.getmousepos()
    if pos.winid == win and pos.line > 0 then
      local line = vim.api.nvim_buf_get_lines(buf, pos.line - 1, pos.line, false)[1] or ""
      local target = markdown_link_at(line, pos.column)
      if target then
        M.open(target, opts)
        return
      end
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "n", false)
  end, { buffer = buf, nowait = true, desc = "Clicar em link Markdown" })
end

return M