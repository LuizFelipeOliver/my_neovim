local acp = require("config.module-ai.acp")
local hud = require("config.module-ai.hud")
local prompts = require("config.module-ai.prompts")
local palette = require("config.module-ai.palette")
local providers = require("config.module-ai.providers")
local file_nav = require("config.ui.file_nav")

local M = {
  acp = acp,
  hud = hud,
  prompts = prompts,
  palette = palette,
  providers = providers,
  file_nav = file_nav,
}

local MAX_INLINE_LINES = 100
local MAX_INLINE_CHARS = 6000
local MAX_SCOPE_DIAGNOSTICS = 12
local FALLBACK_CONTEXT_LINES = 10
local LSP_VERIFY_TIMEOUT_MS = 1200
local MAX_FIND_FILES = 250

local target_ns = vim.api.nvim_create_namespace("module_ai_targets")
local target_augroup = vim.api.nvim_create_augroup("ModuleAiTargetMarks", { clear = true })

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

local function rel_path(root, buf)
  local file = vim.api.nvim_buf_get_name(buf or 0)
  if file == "" then
    return "[buffer]"
  end
  return vim.fs.relpath(root, file) or file
end

local function visual_bounds()
  local l1 = vim.fn.line("v")
  local l2 = vim.fn.line(".")
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "nx", false)
  if l1 > l2 then
    l1, l2 = l2, l1
  end
  return l1, l2
end

local function selection_ref(visual)
  local root = acp.root()
  local path = rel_path(root, 0)
  if not visual then
    local lnum = vim.fn.line(".")
    return string.format("%s:%d", path, lnum), lnum - 1
  end
  local l1, l2 = visual_bounds()
  return string.format("%s:%d-%d", path, l1, l2), l2 - 1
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

local SCOPE_WRAPPERS = {
  export_statement = true,
  lexical_declaration = true,
  variable_declaration = true,
  variable_declarator = true,
  assignment_statement = true,
  assignment_expression = true,
  expression_statement = true,
  expression_list = true,
  short_var_declaration = true,
}

local function is_scope_node(node_type)
  return node_type:find("function") ~= nil
    or node_type:find("method") ~= nil
    or node_type == "func_literal"
    or node_type:find("^class_") ~= nil
    or node_type == "impl_item"
    or node_type == "struct_item"
    or node_type == "type_declaration"
    or node_type == "interface_declaration"
end

local function contains_scope_node(node, max_depth)
  if not node then
    return false
  end
  local t = node:type()
  if is_scope_node(t) then
    return true
  end
  if max_depth <= 0 or not SCOPE_WRAPPERS[t] then
    return false
  end
  for child in node:iter_children() do
    if child:named() and contains_scope_node(child, max_depth - 1) then
      return true
    end
  end
  return false
end

local function climb_scope_wrappers(node)
  local cur = node
  while cur do
    local p = cur:parent()
    if p and SCOPE_WRAPPERS[p:type()] then
      cur = p
    else
      break
    end
  end
  return cur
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

      -- Fallback para bloco /* ... */ quando não há parser Treesitter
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

      -- Continuação de comentários de linha consecutivos (apenas se a linha iniciar com comentário)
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

local function git_diff_ranges(root, rel)
  local res = vim.system({ "git", "-C", root, "diff", "-U0", "--", rel }, { text = true }):wait()
  if res.code ~= 0 or not res.stdout or res.stdout == "" then
    return nil
  end
  local ranges = {}
  for start_s, count_s in res.stdout:gmatch("@@ %-%d+,?%d* %+(%d+),?(%d*) @@") do
    local s = tonumber(start_s)
    local c = tonumber(count_s) or 1
    if c > 0 then
      table.insert(ranges, c == 1 and ("L" .. s) or string.format("L%d-%d", s, s + c - 1))
    end
  end
  return #ranges > 0 and table.concat(ranges, ", ") or nil
end

local function brace_delta(line)
  local stripped = line:gsub([[\\.]], ""):gsub([["[^"]*"]], ""):gsub([['[^']*']], ""):gsub([[`[^`]*`]], ""):gsub("//.*$", "")
  local opens = select(2, stripped:gsub("{", ""))
  local closes = select(2, stripped:gsub("}", ""))
  return opens - closes, opens > 0
end

local function brace_enclosing_range(buf, lnum_1, end_lnum_1)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local n = #lines
  if n == 0 then
    return nil, nil
  end

  local start_line = nil
  -- Caso 1: comentário logo acima de uma declaração que abre `{` nas próximas 1-4 linhas
  local cur_trimmed = vim.trim(lines[lnum_1] or "")
  if cur_trimmed:match("^[/%-#;%*]") then
    local probe = end_lnum_1 + 1
    while probe <= n and vim.trim(lines[probe]):match("^[/%-#;%*]") do
      probe = probe + 1
    end
    for k = probe, math.min(n, probe + 3) do
      local _, has_open = brace_delta(lines[k])
      if has_open then
        start_line = probe
        break
      end
    end
  end

  -- Caso 2: comentário/cursor dentro de uma função top-level com `{`
  if not start_line then
    for k = lnum_1, math.max(1, lnum_1 - 150), -1 do
      local ln = lines[k]
      if ln:match("^%S") and not ln:match("^[/%-#;%*]") then
        local _, has_open = brace_delta(ln)
        if has_open then
          start_line = k
          break
        end
      end
    end
  end

  if not start_line then
    return nil, nil
  end

  local depth = 0
  local opened = false
  for k = start_line, math.min(n, start_line + 200) do
    local delta, has_open = brace_delta(lines[k])
    if has_open then
      opened = true
    end
    depth = depth + delta
    if opened and depth <= 0 then
      if k >= end_lnum_1 then
        return math.min(start_line, lnum_1), k
      end
      break
    end
  end
  return nil, nil
end

--- Retorna o intervalo (1-based inclusivo) da função/bloco Treesitter (ou fallback por chaves) ao redor de `lnum_1..end_lnum_1`.
---@param buf integer
---@param lnum_1 integer
---@param end_lnum_1? integer
---@return integer?, integer?
local function ts_enclosing_range(buf, lnum_1, end_lnum_1)
  end_lnum_1 = end_lnum_1 or lnum_1
  local ok_p, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok_p or not parser then
    return brace_enclosing_range(buf, lnum_1, end_lnum_1)
  end
  local ok_parse = pcall(function()
    parser:parse()
  end)
  if not ok_parse then
    return brace_enclosing_range(buf, lnum_1, end_lnum_1)
  end

  local line = vim.api.nvim_buf_get_lines(buf, lnum_1 - 1, lnum_1, false)[1] or ""
  local col = (line:find("%S") or 1) - 1
  local ok_n, node = pcall(vim.treesitter.get_node, { bufnr = buf, pos = { lnum_1 - 1, col } })
  if not ok_n or not node then
    return nil, nil
  end

  -- Sobe até o nó raiz do comentário quando a tag está em comentário
  while node:parent() and node:parent():type():find("comment") do
    node = node:parent()
  end

  local cur = node
  while cur do
    if is_scope_node(cur:type()) then
      local outer = climb_scope_wrappers(cur)
      local sr, _, er = outer:range()
      return math.min(sr + 1, lnum_1), math.max(er + 1, end_lnum_1)
    end
    cur = cur:parent()
  end

  -- Comentário @ai logo acima de uma função/declaração (pula linhas consecutivas de comentário)
  local sib = node:next_named_sibling()
  while sib and sib:type():find("comment") do
    sib = sib:next_named_sibling()
  end
  if sib and contains_scope_node(sib, 4) then
    local sr, _, er = sib:range()
    if sr <= end_lnum_1 + 1 then
      return math.min(sr + 1, lnum_1), math.max(er + 1, end_lnum_1)
    end
  end
  return nil, nil
end

local function merge_ranges(ranges)
  if not ranges or #ranges == 0 then
    return {}
  end
  local sorted = {}
  for _, r in ipairs(ranges) do
    table.insert(sorted, { start_lnum = r.start_lnum, end_lnum = r.end_lnum })
  end
  table.sort(sorted, function(a, b)
    if a.start_lnum == b.start_lnum then
      return a.end_lnum < b.end_lnum
    end
    return a.start_lnum < b.start_lnum
  end)
  local merged = { sorted[1] }
  for i = 2, #sorted do
    local cur = merged[#merged]
    local nxt = sorted[i]
    if nxt.start_lnum <= cur.end_lnum + 2 then
      if nxt.end_lnum > cur.end_lnum then
        cur.end_lnum = nxt.end_lnum
      end
    else
      table.insert(merged, nxt)
    end
  end
  return merged
end

local function code_fence(text)
  local longest = 0
  for ticks in text:gmatch("`+") do
    if #ticks > longest then
      longest = #ticks
    end
  end
  return string.rep("`", math.max(3, longest + 1))
end

local function tag_range(buf, lnum, end_lnum, line_count)
  local er_in = end_lnum or lnum
  if buf then
    local sr, er = ts_enclosing_range(buf, lnum, er_in)
    if sr and er then
      return {
        start_lnum = math.max(1, sr),
        end_lnum = math.min(line_count, er),
      }
    end
  end
  return {
    start_lnum = math.max(1, lnum - FALLBACK_CONTEXT_LINES),
    end_lnum = math.min(line_count, er_in + FALLBACK_CONTEXT_LINES),
  }
end

local function extract_buf_snippets(buf, ranges, ft, budget)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or not ranges or #ranges == 0 then
    return nil
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  local merged = merge_ranges(ranges)
  local max_lines = budget and budget.lines or MAX_INLINE_LINES
  local max_chars = budget and budget.chars or MAX_INLINE_CHARS

  local blocks = {}
  local total_lines = 0
  local total_chars = 0
  for _, r in ipairs(merged) do
    local sr = math.max(1, math.min(r.start_lnum, line_count))
    local er = math.max(sr, math.min(r.end_lnum, line_count))
    local lines = vim.api.nvim_buf_get_lines(buf, sr - 1, er, false)
    local raw = table.concat(lines, "\n")
    total_lines = total_lines + #lines
    total_chars = total_chars + #raw
    if total_lines > max_lines or total_chars > max_chars then
      return nil
    end
    local fence = code_fence(raw)
    local lang = (type(ft) == "string" and ft ~= "") and ft or ""
    table.insert(blocks, string.format("L%d-%d of %d:\n%s%s\n%s\n%s", sr, er, line_count, fence, lang, raw, fence))
  end

  if #blocks == 0 then
    return nil
  end
  if budget then
    budget.lines = budget.lines - total_lines
    budget.chars = budget.chars - total_chars
  end
  return table.concat(blocks, "\n")
end

local function is_deprecated_diag(d)
  if d._tags and d._tags.deprecated then
    return true
  end
  local lsp_tags = d.user_data and d.user_data.lsp and d.user_data.lsp.tags
  return type(lsp_tags) == "table" and vim.tbl_contains(lsp_tags, 2)
end

local function scope_diagnostics(buf, ranges)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or not ranges or #ranges == 0 then
    return nil
  end
  local diags = vim.diagnostic.get(buf)
  if #diags == 0 then
    return nil
  end

  local seen = {}
  local matched = {}
  for _, d in ipairs(diags) do
    local lnum = d.lnum + 1
    local in_scope = false
    for _, r in ipairs(ranges) do
      if lnum >= r.start_lnum - 2 and lnum <= r.end_lnum + 2 then
        in_scope = true
        break
      end
    end
    local deprecated = is_deprecated_diag(d)
    if in_scope and (d.severity <= vim.diagnostic.severity.WARN or deprecated) then
      local msg = vim.trim((d.message or ""):gsub("%s+", " "))
      local key = lnum .. "\0" .. msg
      if not seen[key] then
        seen[key] = true
        table.insert(matched, {
          lnum = lnum,
          severity = d.severity,
          deprecated = deprecated,
          msg = msg,
          source = (type(d.source) == "string" and d.source ~= "") and d.source or nil,
        })
      end
    end
  end

  if #matched == 0 then
    return nil
  end

  table.sort(matched, function(a, b)
    if a.lnum == b.lnum then
      return a.severity < b.severity
    end
    return a.lnum < b.lnum
  end)

  local out = { "lsp diagnostics in scope:" }
  local limit = math.min(#matched, MAX_SCOPE_DIAGNOSTICS)
  for i = 1, limit do
    local item = matched[i]
    local sev = vim.diagnostic.severity[item.severity] or tostring(item.severity)
    local tag = item.deprecated and (sev .. "/deprecated") or sev
    local src = item.source and (" (" .. item.source .. ")") or ""
    table.insert(out, string.format("- L%d [%s]: %s%s", item.lnum, tag, item.msg, src))
  end
  return table.concat(out, "\n")
end

local function has_lsp(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf) and #vim.lsp.get_clients({ bufnr = buf }) > 0
end

local function error_counts(buf)
  local counts = {}
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return counts
  end
  for _, d in ipairs(vim.diagnostic.get(buf, { severity = vim.diagnostic.severity.ERROR })) do
    local msg = vim.trim((d.message or ""):gsub("%s+", " "))
    if msg ~= "" then
      counts[msg] = (counts[msg] or 0) + 1
    end
  end
  return counts
end

local function diff_new_errors(buf, before_counts)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return {}
  end
  local remaining = vim.deepcopy(before_counts or {})
  local added = {}
  for _, d in ipairs(vim.diagnostic.get(buf, { severity = vim.diagnostic.severity.ERROR })) do
    local msg = vim.trim((d.message or ""):gsub("%s+", " "))
    if msg ~= "" then
      if (remaining[msg] or 0) > 0 then
        remaining[msg] = remaining[msg] - 1
      else
        table.insert(added, {
          lnum = d.lnum + 1,
          col = (d.col or 0) + 1,
          msg = msg,
          source = (type(d.source) == "string" and d.source ~= "") and d.source or nil,
        })
      end
    end
  end
  table.sort(added, function(a, b)
    return a.lnum < b.lnum
  end)
  if #added > MAX_SCOPE_DIAGNOSTICS then
    added = vim.list_slice(added, 1, MAX_SCOPE_DIAGNOSTICS)
  end
  return added
end

-- shortcut: waits for the first DiagnosticChanged (up to 1.2s), multi-server buffers where a fast linter fires before a slow compiler may miss the second wave
local function wait_new_lsp_errors(buf, before_counts, cb)
  local settled = false
  local au_id
  local function finish()
    if settled then
      return
    end
    settled = true
    if au_id then
      pcall(vim.api.nvim_del_autocmd, au_id)
    end
    cb(diff_new_errors(buf, before_counts))
  end
  au_id = vim.api.nvim_create_autocmd("DiagnosticChanged", {
    buffer = buf,
    once = true,
    callback = finish,
  })
  vim.defer_fn(finish, LSP_VERIFY_TIMEOUT_MS)
end

local function env_hints(root, ft, buf)
  local hints = {}
  if root and vim.uv.fs_stat(root .. "/AGENTS.md") ~= nil then
    table.insert(hints, "repo contract: follow AGENTS.md")
  end
  if ft == "lua" then
    local v = vim.version()
    table.insert(hints, string.format("env: Neovim v%d.%d.%d", v.major, v.minor, v.patch))
  end
  if has_lsp(buf) then
    table.insert(hints, "lsp: active — skip syntax/compile/typecheck commands; use run_command only for behavioral/unit tests")
  end
  return hints
end

local function is_warm_session(root, file, prompt_key)
  local info = acp.session_info(root, file)
  return info ~= nil
    and not info.busy
    and info.sid ~= nil
    and info.turns > 0
    and info.turns < info.max_turns
    and info.seen_prompts ~= nil
    and info.seen_prompts[prompt_key] == true
end

local function format_tag_target(buf, lnum, text, opts)
  opts = opts or {}
  local end_lnum = opts.end_lnum or lnum
  local line_label = end_lnum > lnum and string.format("L%d-%d", lnum, end_lnum) or ("L" .. lnum)
  local prefix = (opts.index and opts.total) and string.format("[%d/%d] ", opts.index, opts.total) or ""
  local sr, er
  if buf then
    sr, er = ts_enclosing_range(buf, lnum, end_lnum)
  end
  if sr and er then
    return string.format("- %s%s (scope L%d-%d): %s", prefix, line_label, sr, er, text)
  end
  return string.format("- %s%s: %s", prefix, line_label, text)
end

local function extract_full_or_ranges(buf, ranges, ft)
  local line_count = vim.api.nvim_buf_line_count(buf)
  if line_count > 0 and line_count <= MAX_INLINE_LINES then
    local full = { { start_lnum = 1, end_lnum = line_count } }
    local full_snip = extract_buf_snippets(buf, full, ft)
    if full_snip then
      return full_snip, full, true
    end
  end
  return extract_buf_snippets(buf, ranges, ft), ranges, false
end

local function format_edit_targets(rel, buf, tags, header, root)
  local total = #tags
  local line_count = vim.api.nvim_buf_line_count(buf)
  local ft = vim.bo[buf].filetype
  local ranges = {}
  local target_lines = {}
  for idx, t in ipairs(tags) do
    table.insert(ranges, tag_range(buf, t.lnum, t.end_lnum, line_count))
    table.insert(target_lines, format_tag_target(buf, t.lnum, t.text, {
      end_lnum = t.end_lnum,
      index = idx,
      total = total,
    }))
  end
  local merged = merge_ranges(ranges)
  local snippet, active_ranges, is_full = extract_full_or_ranges(buf, merged, ft)
  local diags = scope_diagnostics(buf, active_ranges)

  if not header then
    if is_full then
      header = string.format(
        "targets (total: %d; entire file shown below — do NOT call read_file on this file; implement ALL %d targets and remove EVERY @ai/@err tag before replying OK):",
        total,
        total
      )
    elseif snippet then
      header = string.format(
        "targets (total: %d; code snippet(s) below match disk — skip read_file on this file unless you need lines outside the shown range; implement ALL %d targets and convert/remove EVERY @ai/@err tag before replying OK):",
        total,
        total
      )
    else
      header = string.format(
        "targets (total: %d; read only the listed ranges with ~15 lines context when no scope is given; implement ALL %d targets and convert/remove EVERY @ai/@err tag before replying OK):",
        total,
        total
      )
    end
  end

  local out = {
    "file: " .. rel,
    header,
  }
  vim.list_extend(out, target_lines)
  vim.list_extend(out, env_hints(root, ft, buf))
  if diags then
    table.insert(out, diags)
  end
  if snippet then
    local label = is_full
      and "code (entire file on disk; do NOT call read_file on this file):\n"
      or "code (exact file content; skip read_file on this file unless outside range):\n"
    table.insert(out, label .. snippet)
  end
  return table.concat(out, "\n")
end

--- Monta contexto enxuto para modo `edit`: seleção > tags `@ai`/`@err` > `git diff` > arquivo.
---@param root string
---@param buf integer
---@param visual boolean
---@return string, integer, { lnum: integer, end_lnum: integer, kind: "ai"|"err", text: string }[]?
function M.build_edit_context(root, buf, visual)
  local ft = vim.bo[buf].filetype
  if visual then
    local l1, l2 = visual_bounds()
    local rel = rel_path(root, buf)
    local line_count = vim.api.nvim_buf_line_count(buf)
    local diag_ranges = { { start_lnum = l1, end_lnum = l2 } }
    local snip_ranges = (l2 - l1 + 1 > 60)
      and diag_ranges
      or { { start_lnum = math.max(1, l1 - 5), end_lnum = math.min(line_count, l2 + 5) } }
    local diags = scope_diagnostics(buf, diag_ranges)
    local snippet = extract_buf_snippets(buf, snip_ranges, ft)
    local out = { string.format("file: %s:%d-%d", rel, l1, l2) }
    vim.list_extend(out, env_hints(root, ft, buf))
    if diags then
      table.insert(out, diags)
    end
    if snippet then
      table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
    end
    return table.concat(out, "\n"), l2 - 1, nil
  end
  local rel = rel_path(root, buf)
  local cursor_line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local tags = M.scan_tags(buf)
  if #tags > 0 then
    return format_edit_targets(rel, buf, tags, nil, root), cursor_line_0, tags
  end
  local ranges = git_diff_ranges(root, rel)
  local out = {
    ranges
      and string.format("file: %s\nmodified ranges (read only these ranges): %s", rel, ranges)
      or ("file: " .. rel),
  }
  vim.list_extend(out, env_hints(root, ft, buf))
  return table.concat(out, "\n"), cursor_line_0, nil
end

local MAX_BATCH_FILES = 15
local PROJECT_TAG_PATTERN = [[((//|--|#|/\*|\*|<!--|;)([^[:alnum:]_]*|.*[^[:alnum:]_])|^\s*)@(ai|err)\b]]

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
  for line in res.stdout:gmatch("[^\r\n]+") do
    local file, lnum, col, text = line:match("^(.-):(%d+):(%d+):(.*)$")
    if file then
      table.insert(items, {
        file = file,
        lnum = tonumber(lnum),
        col = tonumber(col),
        text = vim.trim(text),
      })
    end
  end
  return items
end

--- Abre todos os `@ai` / `@err` do projeto na quickfix list.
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

--- Executa todas as tags `@ai` / `@err` do projeto em um único turno ACP.
function M.run_project_batch()
  local root = acp.root()
  local loaded_by_rel = {}
  local root_prefix = root == "/" and "/" or (root .. "/")
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == "" then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and vim.startswith(vim.fs.normalize(name), root_prefix) then
        if vim.bo[b].modified then
          vim.api.nvim_buf_call(b, function()
            vim.cmd("silent update")
          end)
        end
        loaded_by_rel[rel_path(root, b)] = b
      end
    end
  end

  local items, err = M.scan_project_tags(root)
  if not items then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end
  if #items == 0 then
    vim.notify("[ai] Nenhuma tag @ai/@err encontrada no projeto", vim.log.levels.INFO)
    return
  end

  local file_order = {}
  local by_file = {}
  for _, item in ipairs(items) do
    if not by_file[item.file] then
      by_file[item.file] = {}
      table.insert(file_order, item.file)
    end
    table.insert(by_file[item.file], item)
  end

  if #file_order > MAX_BATCH_FILES then
    vim.notify("[ai] Muitos arquivos com @ai/@err (" .. #file_order .. "); revise com :AiTags", vim.log.levels.WARN)
    M.open_project_tags(root)
    return
  end

  local single_buf = #file_order == 1 and loaded_by_rel[file_order[1]] or nil
  local ft = single_buf and vim.bo[single_buf].filetype or nil
  local total = #items
  local idx = 0
  local out = {
    string.format(
      "targets (multi-file; total: %d; read listed ranges with ~15 lines context when no snippet is shown; implement ALL %d targets and convert/remove EVERY @ai/@err tag before replying OK):",
      total,
      total
    ),
  }
  vim.list_extend(out, env_hints(root, ft, single_buf))
  local budget = { lines = MAX_INLINE_LINES, chars = MAX_INLINE_CHARS }
  for _, rel in ipairs(file_order) do
    table.insert(out, "file: " .. rel)
    local b = loaded_by_rel[rel]
    local line_count = b and vim.api.nvim_buf_line_count(b) or nil
    local file_ranges = {}
    for _, t in ipairs(by_file[rel]) do
      idx = idx + 1
      table.insert(out, format_tag_target(b, t.lnum, t.text, { index = idx, total = total }))
      if b and line_count then
        table.insert(file_ranges, tag_range(b, t.lnum, t.end_lnum, line_count))
      end
    end
    if b and #file_ranges > 0 then
      local merged = merge_ranges(file_ranges)
      local diags = scope_diagnostics(b, merged)
      if diags then
        table.insert(out, diags)
      end
      local snippet = extract_buf_snippets(b, merged, vim.bo[b].filetype, budget)
      if snippet then
        table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
      end
    end
  end

  local built, build_err = prompts.build("generate-pseudocode", table.concat(out, "\n"), ft)
  if not built then
    vim.notify("[ai] " .. build_err, vim.log.levels.ERROR)
    return
  end

  M.run({
    text = built,
    buf = vim.api.nvim_get_current_buf(),
    line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1,
    label = string.format("batch (%d %s)", #file_order, #file_order == 1 and "file" or "files"),
    mode = "edit",
    root = root,
    fresh = true,
  })
end

local function cached_root(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local r = vim.b[buf].ai_root
  if type(r) == "string" and r ~= "" then
    return r
  end
  r = acp.root()
  vim.b[buf].ai_root = r
  return r
end

local function short_model_label(model_id)
  if type(model_id) ~= "string" or model_id == "" then
    return nil
  end
  local s = model_id:lower()
  s = s:gsub("^gemini%-4%-", ""):gsub("^gemini%-", ""):gsub("^claude%-", "")
  s = s:gsub("%-medium$", "-m"):gsub("%-high$", "-h"):gsub("%-xhigh$", "-xh"):gsub("%-low$", "-l")
  return s
end

--- Texto compacto e estado ocupado para statusline (sem I/O de disco após cache por buffer).
---@return string text, boolean busy
function M.statusline()
  local prov = providers.current().name
  local root = cached_root(0)
  local buf_name = vim.bo[0].buftype == "" and vim.api.nvim_buf_get_name(0) or ""
  local rel = buf_name ~= "" and (vim.fs.relpath(root, buf_name) or buf_name) or nil
  local info = acp.session_info(root, rel)
  local model = short_model_label((info and info.model) or acp.current_model(prov))
  local base = model and ("AI:" .. prov .. ":" .. model) or ("AI:" .. prov)
  if not info then
    return base, false
  end
  local parts = { base }
  if info.busy then
    table.insert(parts, "●")
  end
  if info.turns and info.turns > 0 then
    table.insert(parts, string.format("%d/%d", info.turns, info.max_turns or 6))
  end
  return table.concat(parts, " "), info.busy == true
end

--- Executa um prompt via ACP exibindo telemetria no HUD inline ou no painel flutuante.
---@param opts { text: string, buf?: integer, line_0?: integer, label?: string, mode?: "edit"|"answer", root?: string, file?: string, fresh?: boolean, prompt_key?: string, on_complete?: fun(err?: table) }
---@return table card
function M.run(opts)
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  local line_0 = opts.line_0 or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  local mode = opts.mode or "answer"
  local text = opts.text

  if mode == "edit" then
    if vim.api.nvim_buf_get_name(buf) ~= "" and vim.bo[buf].modified then
      vim.api.nvim_buf_call(buf, function()
        vim.cmd("silent update")
      end)
    end
    text = text .. '\n\nEdit directly on disk. When done, reply ONLY with "OK" (or 1 short line if blocked).'
  end

  local card = mode == "answer"
    and hud.start_buffer({ label = opts.label or "AGY" })
    or hud.start(buf, line_0, { label = opts.label or "AGY" })

  acp.send(text, {
    on_thought = function()
      card:set_status("thinking")
    end,
    on_tool = function(info)
      card:push_tool(info)
    end,
    on_chunk = function(delta)
      card:push_chunk(delta)
    end,
    on_done = function(err)
      if mode == "edit" then
        if vim.api.nvim_buf_is_valid(buf) then
          vim.api.nvim_buf_call(buf, function()
            vim.cmd("silent! checktime")
          end)
        else
          vim.cmd("silent! checktime")
        end
      end
      card:finish(err)
      if opts.on_complete then
        opts.on_complete(err)
      end
    end,
  }, { root = opts.root, file = opts.file, fresh = opts.fresh, prompt_key = opts.prompt_key })
  return card
end

local function repo_files_context(root)
  local res = vim.system({ "rg", "--files" }, { cwd = root, text = true }):wait()
  if res.code ~= 0 or not res.stdout or res.stdout == "" then
    return nil
  end
  local files = vim.split(vim.trim(res.stdout), "\n", { plain = true, trimempty = true })
  if #files == 0 or #files > MAX_FIND_FILES then
    return nil
  end
  local open_set = {}
  local root_prefix = root == "/" and "/" or (root .. "/")
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[b].buflisted and vim.bo[b].buftype == "" then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and vim.startswith(vim.fs.normalize(name), root_prefix) then
        local rel = vim.fs.relpath(root, name)
        if rel then
          open_set[rel] = true
        end
      end
    end
  end
  for i, f in ipairs(files) do
    if open_set[f] then
      files[i] = f .. " [open]"
    end
  end
  return "repository files:\n" .. table.concat(files, "\n")
end

--- Busca semântica via IA pelo(s) arquivo(s) correspondentes à descrição (abre #1 e envia relacionados para a quickfix).
---@param query string
function M.find_file(query)
  local clean_query = vim.trim(query or "")
  if clean_query == "" then
    vim.notify("[ai] Informe o que você procura", vim.log.levels.WARN)
    return
  end

  local root = acp.root()
  local target_win = vim.api.nvim_get_current_win()
  local text, err
  if is_warm_session(root, "__find__", "find-file") then
    text = "query: " .. clean_query .. "\n(Use the repository file list from earlier in this session; reply ONLY with 1-4 ranked `path[:line] | short reason` lines.)"
  else
    local files_ctx = repo_files_context(root)
    local ctx = files_ctx and ("query: " .. clean_query .. "\n\n" .. files_ctx) or ("query: " .. clean_query)
    text, err = prompts.build("find-file", ctx)
  end
  if not text then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local card = hud.start(buf, line_0, { label = "find-file" })
  local reply = ""

  acp.send(text, {
    on_thought = function()
      card:set_status("searching")
    end,
    on_tool = function(info)
      card:push_tool(info)
    end,
    on_chunk = function(delta)
      reply = reply .. delta
      card:push_chunk(delta)
    end,
    on_done = function(done_err)
      if done_err then
        card:finish(done_err)
        return
      end
      local targets = file_nav.extract_targets(reply, root)
      if #targets > 0 and file_nav.open(targets[1].raw, { root = root, target_win = target_win }) then
        card:dismiss()
        if #targets > 1 then
          local qf_items = {}
          for _, t in ipairs(targets) do
            table.insert(qf_items, {
              filename = t.path,
              lnum = t.lnum or 1,
              col = t.col or 1,
              text = t.desc or t.raw,
            })
          end
          vim.fn.setqflist({}, " ", { title = "AI Find: " .. clean_query, items = qf_items })
          vim.notify(string.format("[ai] +%d relacionado(s) na quickfix (]q / :copen)", #targets - 1), vim.log.levels.INFO)
        end
        return
      end
      local fallback = file_nav.extract_target(reply)
      if fallback and file_nav.open(fallback, { root = root, target_win = target_win }) then
        card:dismiss()
        return
      end
      card:finish(nil)
      vim.notify("[ai] Não foi possível abrir o arquivo sugerido: " .. vim.trim(reply), vim.log.levels.WARN)
    end,
  }, { root = root, file = "__find__", prompt_key = "find-file" })
end

local function format_lsp_error_retry(rel, buf, errs, root)
  local line_count = vim.api.nvim_buf_line_count(buf)
  local ft = vim.bo[buf].filetype
  local out = {
    "file: " .. rel,
    string.format("The previous edit introduced %d new LSP ERROR(s). Fix them without breaking the requested behavior:", #errs),
  }
  local ranges = {}
  for _, e in ipairs(errs) do
    local src = e.source and (" (" .. e.source .. ")") or ""
    table.insert(out, string.format("- L%d:%d [ERROR]: %s%s", e.lnum, e.col, e.msg, src))
    table.insert(ranges, tag_range(buf, e.lnum, e.lnum, line_count))
  end
  vim.list_extend(out, env_hints(root, ft, buf))
  local snippet = extract_buf_snippets(buf, ranges, ft)
  if snippet then
    table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
  end
  return table.concat(out, "\n")
end

local function run_edit_prompt(name, visual)
  local root = acp.root()
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) == "" then
    vim.notify("[ai] Salve o arquivo primeiro — o agente lê do disco", vim.log.levels.WARN)
    return
  end
  if vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
  local rel = rel_path(root, buf)
  local before_errors = error_counts(buf)
  local ctx, line_0, tags = M.build_edit_context(root, buf, visual)

  local function dispatch(prompt_ctx, target_tags, retry_count, retry_tag)
    local text, err
    if is_warm_session(root, rel, name) then
      text = prompt_ctx .. "\n\nFollow the same editing rules from earlier in this session."
    else
      text, err = prompts.build(name, prompt_ctx, vim.bo[buf].filetype)
    end
    if not text then
      vim.notify("[ai] " .. err, vim.log.levels.ERROR)
      return
    end
    if target_tags and #target_tags > 0 then
      M.mark_targets(buf, target_tags, retry_count > 0 and "retry" or "running")
    end
    M.run({
      text = text,
      buf = buf,
      line_0 = line_0,
      label = retry_count > 0 and (name .. " (" .. (retry_tag or "retry") .. ")") or name,
      mode = "edit",
      root = root,
      file = rel,
      prompt_key = name,
      on_complete = function(done_err)
        if done_err or not vim.api.nvim_buf_is_valid(buf) then
          M.clear_target_marks(buf)
          return
        end
        if target_tags and #target_tags > 0 then
          local remaining = M.scan_tags(buf)
          if #remaining > 0 then
            if retry_count < 1 then
              local header = string.format(
                "The previous edit left %d @ai/@err target(s) unresolved. You MUST implement ALL %d remaining targets and convert/remove EVERY @ai/@err tag before replying OK:",
                #remaining,
                #remaining
              )
              local retry_ctx = format_edit_targets(rel, buf, remaining, header, root)
              dispatch(retry_ctx, remaining, retry_count + 1, "retry")
            else
              M.mark_targets(buf, remaining, "pending")
              local lines_list = {}
              for _, t in ipairs(remaining) do
                table.insert(lines_list, "L" .. t.lnum)
              end
              vim.notify(
                string.format(
                  "[ai] %d tag(s) @ai/@err ainda pendente(s) em %s (%s)",
                  #remaining,
                  rel,
                  table.concat(lines_list, ", ")
                ),
                vim.log.levels.WARN
              )
            end
            return
          end
          M.clear_target_marks(buf)
        end

        if retry_count >= 1 or not has_lsp(buf) then
          return
        end
        wait_new_lsp_errors(buf, before_errors, function(new_errs)
          if #new_errs == 0 or not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].modified then
            return
          end
          local info = acp.session_info(root)
          if info and info.busy then
            return
          end
          dispatch(format_lsp_error_retry(rel, buf, new_errs, root), nil, retry_count + 1, "lsp-fix")
        end)
      end,
    })
  end

  dispatch(ctx, tags, 0)
end

local function scan_test_tags(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local tags = {}
  for i, line in ipairs(lines) do
    if line:find("@test%f[%W]") then
      table.insert(tags, { lnum = i, text = vim.trim(line) })
    end
  end
  return tags
end

--- Monta contexto para a skill `write-tests`: seleção > tags `@test` > função Treesitter > arquivo.
---@param root string
---@param buf integer
---@param line_0 integer
---@param ref? string
---@return string
function M.build_test_context(root, buf, line_0, ref)
  local rel = rel_path(root, buf)
  local ft = vim.bo[buf].filetype
  local line_count = vim.api.nvim_buf_line_count(buf)
  local out = {}
  local ranges = {}

  local s_str, e_str
  if ref then
    s_str, e_str = ref:match(":(%d+)%-(%d+)$")
  end
  if s_str and e_str then
    table.insert(out, "target: " .. ref)
    table.insert(ranges, { start_lnum = tonumber(s_str), end_lnum = tonumber(e_str) })
  else
    local tags = scan_test_tags(buf)
    if #tags > 0 then
      table.insert(out, "file: " .. rel)
      table.insert(out, "targets (write tests covering every @test note and remove resolved @test comments):")
      for _, t in ipairs(tags) do
        table.insert(out, format_tag_target(buf, t.lnum, t.text))
        table.insert(ranges, tag_range(buf, t.lnum, t.lnum, line_count))
      end
    else
      local sr, er = ts_enclosing_range(buf, line_0 + 1)
      if sr and er then
        table.insert(out, string.format("file: %s\ntarget scope: L%d-%d", rel, sr, er))
        table.insert(ranges, { start_lnum = sr, end_lnum = er })
      else
        table.insert(out, "file: " .. rel)
        if line_count > 0 and line_count <= MAX_INLINE_LINES then
          table.insert(ranges, { start_lnum = 1, end_lnum = line_count })
        end
      end
    end
  end

  vim.list_extend(out, env_hints(root, ft, buf))
  local snippet = #ranges > 0 and extract_buf_snippets(buf, ranges, ft) or nil
  if snippet then
    table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
  end
  return table.concat(out, "\n")
end

--- Executa uma skill de `prompts/skill/*.md` com contexto opcional.
---@param skill_name string
---@param extra? string
---@param opts? { buf?: integer, line_0?: integer, ref?: string, root?: string }
function M.run_skill(skill_name, extra, opts)
  opts = opts or {}
  local mode = prompts.skill_mode(skill_name)
  if mode == "navigate" then
    M.find_file(extra or "")
    return
  end

  local root = opts.root or acp.root()
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if mode == "edit" and vim.api.nvim_buf_get_name(buf) ~= "" and vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
  local line_0 = opts.line_0 or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  local base_ctx = skill_name == "write-tests"
    and M.build_test_context(root, buf, line_0, opts.ref)
    or (opts.ref or rel_path(root, buf))
  local payload = base_ctx .. ((extra and extra ~= "") and ("\n" .. extra) or "")
  local built, err = prompts.build_skill(skill_name, payload, vim.bo[buf].filetype)
  if not built then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end

  M.run({
    text = built,
    buf = buf,
    line_0 = line_0,
    label = skill_name,
    mode = mode,
    root = root,
    file = mode == "edit" and rel_path(root, buf) or nil,
    fresh = skill_name == "create-agents",
  })
end

local function build_palette_answer_prompt(root, buf, ref, line_0, question)
  local parts = { ref }
  if question ~= "" then
    table.insert(parts, question)
  end
  if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "" then
    local line_count = vim.api.nvim_buf_line_count(buf)
    local ft = vim.bo[buf].filetype
    local s_str, e_str = ref:match(":(%d+)%-(%d+)$")
    local snippet, active_ranges, is_full
    if s_str and e_str then
      active_ranges = { { start_lnum = tonumber(s_str), end_lnum = tonumber(e_str) } }
      snippet = extract_buf_snippets(buf, active_ranges, ft)
    else
      local fallback = { tag_range(buf, line_0 + 1, line_0 + 1, line_count) }
      snippet, active_ranges, is_full = extract_full_or_ranges(buf, fallback, ft)
    end
    local diags = scope_diagnostics(buf, active_ranges)
    if diags then
      table.insert(parts, diags)
    end
    if snippet then
      local label = is_full
        and "code (entire file on disk; do NOT call read_file on this file):\n"
        or "code (skip read_file on this file unless outside range):\n"
      table.insert(parts, label .. snippet)
    end
  end
  return table.concat(parts, "\n\n")
end

local function open_palette(visual)
  local root = acp.root()
  local ref, line_0 = selection_ref(visual)
  local buf = vim.api.nvim_get_current_buf()
  local file = (vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) ~= "") and rel_path(root, buf) or nil
  palette.open({
    ref = ref,
    on_submit = function(text, skill_name)
      if skill_name then
        M.run_skill(skill_name, text, { buf = buf, line_0 = line_0, ref = ref, root = root })
        return
      end
      M.run({
        text = build_palette_answer_prompt(root, buf, ref, line_0, text),
        buf = buf,
        line_0 = line_0,
        label = ref,
        mode = "answer",
        root = root,
        file = file,
      })
    end,
  })
end

local function open_find_palette()
  palette.open({
    ref = vim.fs.basename(acp.root()),
    title_tag = "find-file",
    allow_skills = false,
    on_submit = function(text)
      M.find_file(text)
    end,
  })
end

local function send_diagnostics(visual)
  local l1, l2
  if visual then
    l1, l2 = visual_bounds()
  end
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) ~= "" and vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
  local diags = vim.diagnostic.get(buf)
  local root = acp.root()
  local rel = rel_path(root, buf)
  local ft = vim.bo[buf].filetype
  local line_count = vim.api.nvim_buf_line_count(buf)
  local lines = { "Corrija os diagnostics em " .. rel .. ":" }
  local diag_ranges = {}
  local count = 0
  for _, d in ipairs(diags) do
    local in_range = not visual or (d.lnum >= l1 - 1 and d.lnum <= l2 - 1)
    if in_range and d.severity <= vim.diagnostic.severity.WARN then
      count = count + 1
      local lnum = d.lnum + 1
      table.insert(diag_ranges, {
        start_lnum = math.max(1, lnum - FALLBACK_CONTEXT_LINES),
        end_lnum = math.min(line_count, lnum + FALLBACK_CONTEXT_LINES),
      })
      table.insert(
        lines,
        string.format("%s %d:%d: %s", vim.diagnostic.severity[d.severity], lnum, d.col + 1, (d.message:gsub("%s+", " ")))
      )
    end
  end
  if count == 0 then
    vim.notify("[ai] Sem ERROR/WARN diagnostics neste escopo", vim.log.levels.INFO)
    return
  end
  vim.list_extend(lines, env_hints(root, ft, buf))
  local snippet = extract_buf_snippets(buf, diag_ranges, ft)
  if snippet then
    table.insert(lines, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
  end
  M.run({
    text = table.concat(lines, "\n"),
    buf = buf,
    line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1,
    label = "diagnostics",
    mode = "edit",
    root = root,
    file = rel,
  })
end

vim.api.nvim_create_user_command("AiSkill", function(cmd_opts)
  local root = acp.root()
  local buf = vim.api.nvim_get_current_buf()
  local rel = rel_path(root, buf)
  local ref = cmd_opts.range == 2 and string.format("%s:%d-%d", rel, cmd_opts.line1, cmd_opts.line2) or rel
  local line_0 = cmd_opts.range == 2 and (cmd_opts.line2 - 1) or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  local run_opts = { buf = buf, line_0 = line_0, ref = ref, root = root }

  if cmd_opts.fargs[1] then
    local extra = table.concat(vim.list_slice(cmd_opts.fargs, 2), " ")
    M.run_skill(cmd_opts.fargs[1], extra, run_opts)
    return
  end

  local items = prompts.list_skills()
  if #items == 0 then
    vim.notify("[ai] Nenhuma skill encontrada em prompts/skill/", vim.log.levels.WARN)
    return
  end
  vim.ui.select(items, {
    prompt = "Executar skill (" .. ref .. "):",
    format_item = function(item)
      return item.name
    end,
  }, function(choice)
    if choice then
      M.run_skill(choice.name, nil, run_opts)
    end
  end)
end, {
  nargs = "*",
  range = true,
  complete = function(arg_lead, cmdline)
    if #vim.split(cmdline, "%s+", { trimempty = false }) > 2 then
      return {}
    end
    local out = {}
    for _, item in ipairs(prompts.list_skills()) do
      if vim.startswith(item.name, arg_lead) then
        table.insert(out, item.name)
      end
    end
    return out
  end,
  desc = "AI: executar skill de prompts/skill/",
})

vim.api.nvim_create_user_command("AiSwitch", function(cmd_opts)
  local function apply(name)
    local ok, res = providers.set(name)
    if ok then
      vim.notify("[ai] Provider: " .. res.name)
      vim.cmd("redrawstatus")
    else
      vim.notify("[ai] " .. res, vim.log.levels.ERROR)
    end
  end

  if cmd_opts.args ~= "" then
    apply(cmd_opts.args)
    return
  end

  vim.ui.select(providers.list(), {
    prompt = "Trocar AI provider (atual: " .. providers.current().name .. "):",
  }, function(choice)
    if choice then
      apply(choice)
    end
  end)
end, {
  nargs = "?",
  complete = function(arg_lead)
    local out = {}
    for _, name in ipairs(providers.list()) do
      if vim.startswith(name, arg_lead) then
        table.insert(out, name)
      end
    end
    return out
  end,
  desc = "AI: trocar provider ACP (agy/devin)",
})

vim.api.nvim_create_user_command("AiModel", function(cmd_opts)
  local function apply(model_id, label)
    acp.set_model(model_id, nil, function(err)
      if err then
        vim.notify("[ai] Erro ao trocar modelo: " .. tostring(err.message or err), vim.log.levels.ERROR)
        return
      end
      vim.notify("[ai] Model: " .. (label or model_id))
    end)
  end

  if cmd_opts.args ~= "" then
    apply(vim.trim(cmd_opts.args))
    return
  end

  acp.list_models(nil, function(err, models, current)
    if err then
      vim.notify("[ai] " .. tostring(err.message or err), vim.log.levels.ERROR)
      return
    end
    if not models or #models == 0 then
      vim.notify("[ai] Provider atual não expõe lista de modelos via ACP", vim.log.levels.WARN)
      return
    end
    vim.ui.select(models, {
      prompt = "Trocar modelo ACP (atual: " .. tostring(current or "default") .. "):",
      format_item = function(item)
        local mark = item.modelId == current and " ●" or ""
        return string.format("%s [%s]%s", item.name or item.modelId, item.modelId, mark)
      end,
    }, function(choice)
      if choice then
        apply(choice.modelId, choice.name)
      end
    end)
  end)
end, {
  nargs = "?",
  desc = "AI: trocar modelo da sessão ACP",
})

vim.api.nvim_create_user_command("AiRestart", function()
  acp.stop()
  vim.notify("[ai] Worker ACP reiniciado (" .. providers.current().name .. ")")
end, { desc = "AI: reiniciar worker ACP" })

vim.api.nvim_create_user_command("AiTags", function()
  M.open_project_tags()
end, { desc = "AI: listar tags @ai/@err do projeto na quickfix" })

vim.api.nvim_create_user_command("AiBatch", function()
  M.run_project_batch()
end, { desc = "AI: executar tags @ai/@err do projeto em lote" })

vim.keymap.set("n", "<leader>at", function() M.insert_tag("@ai") end, { desc = "AI: inserir comentário @ai" })
vim.keymap.set("n", "<leader>ae", function() run_edit_prompt("generate-pseudocode", false) end, { desc = "AI: executar tags @ai / pseudocode" })
vim.keymap.set("x", "<leader>ae", function() run_edit_prompt("generate-pseudocode", true) end, { desc = "AI: executar seleção" })
vim.keymap.set("n", "<leader>aE", M.run_project_batch, { desc = "AI: executar tags @ai do projeto (batch)" })
vim.keymap.set("n", "<leader>ap", function() open_palette(false) end, { desc = "AI: command palette" })
vim.keymap.set("x", "<leader>ap", function() open_palette(true) end, { desc = "AI: command palette (seleção)" })
vim.keymap.set("n", "<leader>ad", function() send_diagnostics(false) end, { desc = "AI: corrigir diagnostics (ERROR/WARN)" })
vim.keymap.set("x", "<leader>ad", function() send_diagnostics(true) end, { desc = "AI: corrigir diagnostics seleção" })
vim.keymap.set("n", "<leader>ao", hud.expand, { desc = "AI: abrir/fechar painel" })
vim.keymap.set("n", "<leader>ax", function()
  M.clear_target_marks(0)
  hud.clear(function() acp.cancel() end)
end, { desc = "AI: fechar/cancelar HUD" })
vim.keymap.set("n", "<leader>ar", function()
  local root = acp.root()
  local rel = vim.bo[0].buftype == "" and vim.api.nvim_buf_get_name(0) ~= "" and rel_path(root, 0) or nil
  acp.new_session(root, nil, rel)
end, { desc = "AI: nova sessão ACP" })
vim.keymap.set("n", "<leader>fa", open_find_palette, { desc = "Find file (AI)" })

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("ModuleAiLifecycle", { clear = true }),
  callback = acp.stop_all,
})

return M