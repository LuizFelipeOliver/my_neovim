local acp = require("config.module-ai.acp")

local M = {}

local MAX_BATCH_FILES = 15
local PROJECT_TAG_PATTERN = [[((//|--|#|/\*|\*|<!--|;)([^[:alnum:]_]*|.*[^[:alnum:]_])|^\s*)@(ai|err)\b]]

local target_ns = vim.api.nvim_create_namespace("module_ai_targets")
local target_augroup = vim.api.nvim_create_augroup("ModuleAiTargetMarks", { clear = true })

M.MAX_BATCH_FILES = MAX_BATCH_FILES

--- Remove extmarks de alvos `@ai`/`@err` e autocmds associados ao buffer.
---@param buf? integer
function M.clear_target_marks(buf)
  buf = (buf == 0 or not buf) and vim.api.nvim_get_current_buf() or buf
  vim.api.nvim_clear_autocmds({ group = target_augroup, buffer = buf })
  if vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_buf_clear_namespace(buf, target_ns, 0, -1)
  end
end

local function render_target_marks(buf, tags, state)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, target_ns, 0, -1)
  if not tags or #tags == 0 then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  local total = #tags
  for idx, tag in ipairs(tags) do
    local row = math.max(0, math.min(tag.lnum - 1, line_count - 1))
    local label, hl
    if state == "retry" then
      label = string.format(" [%d/%d] ↻", idx, total)
      hl = "DiagnosticWarn"
    elseif state == "pending" then
      label = string.format(" [%d/%d] ⚠ pendente", idx, total)
      hl = "DiagnosticWarn"
    else
      label = string.format(" [%d/%d] ⏳", idx, total)
      hl = tag.kind == "err" and "AiErrTag" or "AiTag"
    end
    vim.api.nvim_buf_set_extmark(buf, target_ns, row, 0, {
      virt_text = { { label, hl } },
      virt_text_pos = "eol",
      priority = 150,
    })
  end
end

--- Marca alvos `@ai`/`@err` com extmarks numerados (`running`, `retry` ou `pending`).
---@param buf? integer
---@param tags? { lnum: integer, end_lnum?: integer, kind?: string, text?: string }[]
---@param state? "running"|"retry"|"pending"
function M.mark_targets(buf, tags, state)
  buf = (buf == 0 or not buf) and vim.api.nvim_get_current_buf() or buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  M.clear_target_marks(buf)
  if not tags or #tags == 0 then
    return
  end
  render_target_marks(buf, tags, state or "running")
  if state == "pending" then
    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost" }, {
      group = target_augroup,
      buffer = buf,
      callback = function()
        if not vim.api.nvim_buf_is_valid(buf) then
          return
        end
        local remaining = M.scan_tags(buf)
        if #remaining == 0 then
          M.clear_target_marks(buf)
        else
          render_target_marks(buf, remaining, "pending")
        end
      end,
    })
  end
end

--- Insere um comentário com tag (ex.: `-- @ai `) usando `commentstring` e entra em Insert.
---@param tag? string Padrão `"@ai"`
function M.insert_tag(tag)
  tag = tag or "@ai"
  local cs = vim.bo.commentstring
  if not cs or cs == "" or not cs:find("%%s") then
    cs = "-- %s"
  end
  local prefix, suffix = cs:match("^(.-)%%s(.*)$")
  prefix = prefix or "-- "
  suffix = suffix or ""
  if prefix ~= "" and not prefix:match("%s$") then
    prefix = prefix .. " "
  end
  if suffix ~= "" and not suffix:match("^%s") then
    suffix = " " .. suffix
  end

  local row = vim.api.nvim_win_get_cursor(0)[1]
  local cur_line = vim.api.nvim_get_current_line()
  local indent = cur_line:match("^(%s*)") or ""
  local text = indent .. prefix .. tag .. " " .. suffix

  if cur_line:match("^%s*$") then
    vim.api.nvim_buf_set_lines(0, row - 1, row, false, { text })
  else
    vim.api.nvim_buf_set_lines(0, row - 1, row - 1, false, { text })
  end

  local col = #indent + #prefix + #tag + 1
  vim.api.nvim_win_set_cursor(0, { row, col })
  if suffix == "" then
    vim.cmd("startinsert!")
  else
    vim.cmd("startinsert")
  end
end

local function match_tag_kind(line)
  local lower = line:lower()
  if lower:find("^@err%f[^%w_]") or lower:find("[^%w_]@err%f[^%w_]") then
    return "err"
  end
  if lower:find("^@ai%f[^%w_]") or lower:find("[^%w_]@ai%f[^%w_]") then
    return "ai"
  end
  return nil
end

local function ts_comment_end_line(buf, lnum_1, line)
  local col = (line:find("%S") or 1) - 1
  local ok_n, node = pcall(vim.treesitter.get_node, { bufnr = buf, pos = { lnum_1 - 1, col } })
  if not ok_n or not node then
    return nil
  end
  while node do
    local p = node:parent()
    if p and p:type():find("comment") then
      node = p
    else
      break
    end
  end
  if node and node:type():find("comment") then
    local _, _, er = node:range()
    return er + 1
  end
  return nil
end

--- Varre o buffer em busca de anotações `@ai` e `@err` (incluindo comentários multilinha).
---@param buf integer
---@return { lnum: integer, end_lnum: integer, kind: "ai"|"err", text: string }[]
function M.scan_tags(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local has_ts = false
  local ok_p, parser = pcall(vim.treesitter.get_parser, buf)
  if ok_p and parser then
    has_ts = pcall(function()
      parser:parse()
    end)
  end

  local tags = {}
  local i = 1
  while i <= #lines do
    local kind = match_tag_kind(lines[i])
    if kind then
      local end_lnum = i
      if has_ts then
        local ts_end = ts_comment_end_line(buf, i, lines[i])
        if ts_end and ts_end > end_lnum then
          ts_end = math.min(ts_end, #lines)
          for k = i + 1, ts_end do
            if match_tag_kind(lines[k]) then
              break
            end
            end_lnum = k
          end
        end
      end

      if end_lnum == i and lines[i]:find("/%*") and not lines[i]:find("%*/") then
        for k = i + 1, #lines do
          if match_tag_kind(lines[k]) then
            break
          end
          end_lnum = k
          if lines[k]:find("%*/") then
            break
          end
        end
      end

      if end_lnum == i then
        local marker = lines[i]:match("^%s*([/%-#;]+)")
        if marker then
          local escaped = vim.pesc(marker)
          local pat = "^%s*" .. escaped .. "(.*)$"
          while end_lnum + 1 <= #lines and not match_tag_kind(lines[end_lnum + 1]) do
            local rest = lines[end_lnum + 1]:match(pat)
            if rest and vim.trim(rest) ~= "" then
              end_lnum = end_lnum + 1
            else
              break
            end
          end
        end
      end

      local parts = {}
      for k = i, end_lnum do
        local trimmed = vim.trim(lines[k])
        if trimmed ~= "" then
          table.insert(parts, trimmed)
        end
      end

      table.insert(tags, {
        lnum = i,
        end_lnum = end_lnum,
        kind = kind,
        text = table.concat(parts, " | "),
      })
      i = end_lnum + 1
    else
      i = i + 1
    end
  end
  return tags
end

--- Varre comentários com `@test` no buffer.
---@param buf integer
---@return { lnum: integer, text: string }[]
function M.scan_test_tags(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local tags = {}
  for i, line in ipairs(lines) do
    if line:find("@test%f[%W]") then
      table.insert(tags, { lnum = i, text = vim.trim(line) })
    end
  end
  return tags
end

--- Varre comentários com `@ai` / `@err` no projeto via `rg` (0 tokens de busca).
---@param root? string
---@return { file: string, lnum: integer, col: integer, text: string }[]?, string?
function M.scan_project_tags(root)
  root = acp.root(root)
  local res = vim.system({ "rg", "--vimgrep", "--no-heading", "-i", "-e", PROJECT_TAG_PATTERN }, { cwd = root, text = true }):wait()
  if res.code == 1 or not res.stdout or res.stdout == "" then
    return {}
  end
  if res.code ~= 0 then
    return nil, res.stderr or "rg failed"
  end
  local items = {}
  for _, line in ipairs(vim.split(vim.trim(res.stdout), "\n", { plain = true, trimempty = true })) do
    local file, lnum_s, col_s, text = line:match("^(.+):(%d+):(%d+):(.*)$")
    if file and lnum_s then
      table.insert(items, {
        file = file,
        lnum = tonumber(lnum_s),
        col = tonumber(col_s) or 1,
        text = vim.trim(text),
      })
    end
  end
  return items
end

--- Abre a quickfix list com todas as tags `@ai` / `@err` do projeto.
---@param root? string
function M.open_project_tags(root)
  root = acp.root(root)
  local items, err = M.scan_project_tags(root)
  if not items then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end
  if #items == 0 then
    vim.notify("[ai] Nenhuma tag @ai/@err encontrada no projeto", vim.log.levels.INFO)
    return
  end
  local qf_items = {}
  for _, item in ipairs(items) do
    table.insert(qf_items, {
      filename = root .. "/" .. item.file,
      lnum = item.lnum,
      col = item.col,
      text = item.text,
    })
  end
  vim.fn.setqflist({}, " ", { title = "AI Tags (@ai/@err)", items = qf_items })
  vim.cmd("copen")
end

return M
