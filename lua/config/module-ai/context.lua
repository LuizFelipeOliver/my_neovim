local acp = require("config.module-ai.acp")
local tags_mod = require("config.module-ai.tags")
local prompts = require("config.module-ai.prompts")

local M = {}

local MAX_INLINE_LINES = 100
local MAX_INLINE_CHARS = 6000
local MAX_SCOPE_DIAGNOSTICS = 12
local FALLBACK_CONTEXT_LINES = 10
local LSP_VERIFY_TIMEOUT_MS = 1200
local MAX_FIND_FILES = 250

M.MAX_INLINE_LINES = MAX_INLINE_LINES
M.MAX_INLINE_CHARS = MAX_INLINE_CHARS
M.FALLBACK_CONTEXT_LINES = FALLBACK_CONTEXT_LINES

function M.rel_path(root, buf)
  local file = vim.api.nvim_buf_get_name(buf or 0)
  if file == "" then
    return "[buffer]"
  end
  return vim.fs.relpath(root, file) or file
end

function M.visual_bounds()
  local l1 = vim.fn.line("v")
  local l2 = vim.fn.line(".")
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "nx", false)
  if l1 > l2 then
    l1, l2 = l2, l1
  end
  return l1, l2
end

function M.selection_ref(visual)
  local root = acp.root()
  local path = M.rel_path(root, 0)
  if not visual then
    local lnum = vim.fn.line(".")
    return string.format("%s:%d", path, lnum), lnum - 1
  end
  local l1, l2 = M.visual_bounds()
  return string.format("%s:%d-%d", path, l1, l2), l2 - 1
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

--- Retorna o intervalo (1-based inclusivo) da função/bloco Treesitter (ou fallback por chaves).
---@param buf integer
---@param lnum_1 integer
---@param end_lnum_1? integer
---@return integer?, integer?
function M.ts_enclosing_range(buf, lnum_1, end_lnum_1)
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

function M.merge_ranges(ranges)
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

function M.tag_range(buf, lnum, end_lnum, line_count)
  local er_in = end_lnum or lnum
  if buf then
    local sr, er = M.ts_enclosing_range(buf, lnum, er_in)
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

function M.extract_buf_snippets(buf, ranges, ft, budget)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or not ranges or #ranges == 0 then
    return nil
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  local merged = M.merge_ranges(ranges)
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

function M.scope_diagnostics(buf, ranges)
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

function M.has_lsp(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf) and #vim.lsp.get_clients({ bufnr = buf }) > 0
end

function M.error_counts(buf)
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

function M.wait_new_lsp_errors(buf, before_counts, cb)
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

function M.env_hints(root, ft, buf)
  local hints = {}
  if root and vim.uv.fs_stat(root .. "/AGENTS.md") ~= nil then
    table.insert(hints, "repo contract: follow AGENTS.md")
  end
  if ft == "lua" then
    local v = vim.version()
    table.insert(hints, string.format("env: Neovim v%d.%d.%d", v.major, v.minor, v.patch))
  end
  if M.has_lsp(buf) then
    table.insert(hints, "lsp: active — skip syntax/compile/typecheck commands; use run_command only for behavioral/unit tests")
  end
  return hints
end

function M.is_warm_session(root, file, prompt_key)
  local info = acp.session_info(root, file)
  return info ~= nil
    and not info.busy
    and info.sid ~= nil
    and info.turns > 0
    and info.turns < info.max_turns
    and info.seen_prompts ~= nil
    and info.seen_prompts[prompt_key] == true
end

function M.format_tag_target(buf, lnum, text, opts)
  opts = opts or {}
  local end_lnum = opts.end_lnum or lnum
  local line_label = end_lnum > lnum and string.format("L%d-%d", lnum, end_lnum) or ("L" .. lnum)
  local prefix = (opts.index and opts.total) and string.format("[%d/%d] ", opts.index, opts.total) or ""
  local sr, er
  if buf then
    sr, er = M.ts_enclosing_range(buf, lnum, end_lnum)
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
    local full_snip = M.extract_buf_snippets(buf, full, ft)
    if full_snip then
      return full_snip, full, true
    end
  end
  return M.extract_buf_snippets(buf, ranges, ft), ranges, false
end

function M.format_edit_targets(rel, buf, tags, header, root)
  local total = #tags
  local line_count = vim.api.nvim_buf_line_count(buf)
  local ft = vim.bo[buf].filetype
  local ranges = {}
  local target_lines = {}
  for idx, t in ipairs(tags) do
    table.insert(ranges, M.tag_range(buf, t.lnum, t.end_lnum, line_count))
    table.insert(target_lines, M.format_tag_target(buf, t.lnum, t.text, {
      end_lnum = t.end_lnum,
      index = idx,
      total = total,
    }))
  end
  local merged = M.merge_ranges(ranges)
  local snippet, active_ranges, is_full = extract_full_or_ranges(buf, merged, ft)
  local diags = M.scope_diagnostics(buf, active_ranges)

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
  vim.list_extend(out, M.env_hints(root, ft, buf))
  if diags then
    table.insert(out, diags)
  end
  local refs_block = M.resolve_explicit_refs(tags, root, rel)
  if refs_block then
    table.insert(out, refs_block)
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
    local l1, l2 = M.visual_bounds()
    local rel = M.rel_path(root, buf)
    local line_count = vim.api.nvim_buf_line_count(buf)
    local diag_ranges = { { start_lnum = l1, end_lnum = l2 } }
    local snip_ranges = (l2 - l1 + 1 > 60)
      and diag_ranges
      or { { start_lnum = math.max(1, l1 - 5), end_lnum = math.min(line_count, l2 + 5) } }
    local diags = M.scope_diagnostics(buf, diag_ranges)
    local snippet = M.extract_buf_snippets(buf, snip_ranges, ft)
    local out = { string.format("file: %s:%d-%d", rel, l1, l2) }
    vim.list_extend(out, M.env_hints(root, ft, buf))
    if diags then
      table.insert(out, diags)
    end
    if snippet then
      table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
    end
    return table.concat(out, "\n"), l2 - 1, nil
  end
  local rel = M.rel_path(root, buf)
  local cursor_line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local tags = tags_mod.scan_tags(buf)
  if #tags > 0 then
    return M.format_edit_targets(rel, buf, tags, nil, root), cursor_line_0, tags
  end
  local ranges = git_diff_ranges(root, rel)
  local out = {
    ranges
      and string.format("file: %s\nmodified ranges (read only these ranges): %s", rel, ranges)
      or ("file: " .. rel),
  }
  vim.list_extend(out, M.env_hints(root, ft, buf))
  return table.concat(out, "\n"), cursor_line_0, nil
end

--- Monta contexto para a skill `write-tests`: seleção > tags `@test` > função Treesitter > arquivo.
---@param root string
---@param buf integer
---@param line_0 integer
---@param ref? string
---@return string
function M.build_test_context(root, buf, line_0, ref)
  local rel = M.rel_path(root, buf)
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
    local tags = tags_mod.scan_test_tags(buf)
    if #tags > 0 then
      table.insert(out, "file: " .. rel)
      table.insert(out, "targets (write tests covering every @test note and remove resolved @test comments):")
      for _, t in ipairs(tags) do
        table.insert(out, M.format_tag_target(buf, t.lnum, t.text))
        table.insert(ranges, M.tag_range(buf, t.lnum, t.lnum, line_count))
      end
    else
      local sr, er = M.ts_enclosing_range(buf, line_0 + 1)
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

  vim.list_extend(out, M.env_hints(root, ft, buf))
  local snippet = #ranges > 0 and M.extract_buf_snippets(buf, ranges, ft) or nil
  if snippet then
    table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
  end
  return table.concat(out, "\n")
end

function M.format_lsp_error_retry(rel, buf, errs, root)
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
    table.insert(ranges, M.tag_range(buf, e.lnum, e.lnum, line_count))
  end
  vim.list_extend(out, M.env_hints(root, ft, buf))
  local snippet = M.extract_buf_snippets(buf, ranges, ft)
  if snippet then
    table.insert(out, "code (exact file content; skip read_file on this file unless outside range):\n" .. snippet)
  end
  return table.concat(out, "\n")
end

function M.build_palette_answer_prompt(root, buf, ref, line_0, question)
  local parts = { ref }
  if question ~= "" then
    table.insert(parts, question)
    local extra = M.inline_refs(question, root, M.rel_path(root, buf))
    if extra then
      table.insert(parts, extra)
    end
  end
  if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "" then
    local line_count = vim.api.nvim_buf_line_count(buf)
    local ft = vim.bo[buf].filetype
    local s_str, e_str = ref:match(":(%d+)%-(%d+)$")
    local snippet, active_ranges, is_full
    if s_str and e_str then
      active_ranges = { { start_lnum = tonumber(s_str), end_lnum = tonumber(e_str) } }
      snippet = M.extract_buf_snippets(buf, active_ranges, ft)
    else
      local fallback = { M.tag_range(buf, line_0 + 1, line_0 + 1, line_count) }
      snippet, active_ranges, is_full = extract_full_or_ranges(buf, fallback, ft)
    end
    local diags = M.scope_diagnostics(buf, active_ranges)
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

function M.repo_files_context(root)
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

local MAX_EXPLICIT_REFS = 4
local MAX_REF_CHARS = 2400
local MAX_GOTO_DEFS = 5
local MAX_GOTO_CHARS = 3000
local LSP_GOTO_TIMEOUT_MS = 320
local MAX_DEF_FN_LINES = 8
local MAX_DEF_TYPE_LINES = 40
local MAX_DEF_DOC_LINES = 8

local function read_file_lines_cached(abs_path)
  local existing = vim.fn.bufnr(abs_path, false)
  if existing ~= -1 and vim.api.nvim_buf_is_loaded(existing) then
    return vim.api.nvim_buf_get_lines(existing, 0, -1, false)
  end
  if vim.fn.filereadable(abs_path) == 1 then
    return vim.fn.readfile(abs_path)
  end
  return nil
end

local function format_snippet_block(rel, sr, er, lines, ft)
  local raw = table.concat(vim.list_slice(lines, sr, er), "\n")
  local fence = code_fence(raw)
  local lang = (type(ft) == "string" and ft ~= "") and ft or ""
  return string.format("%s:L%d-%d\n%s%s\n%s\n%s", rel, sr, er, fence, lang, raw, fence)
end

local function is_def_fn_node(t)
  return (t:find("function") ~= nil or t:find("method") ~= nil or t == "func_literal") and t:find("call") == nil
end

local function is_def_type_node(t)
  return t:find("^class_") ~= nil
    or t:find("^enum_") ~= nil
    or t:find("struct") ~= nil
    or t:find("interface") ~= nil
    or t:find("trait") ~= nil
    or t:find("type_alias") ~= nil
    or t == "type_declaration"
    or t == "type_spec"
    or t == "type_item"
    or t == "impl_item"
end

--- Intervalo (1-based) de uma definição: doc comments + assinatura (funções) ou bloco inteiro (tipos), via Treesitter.
---@param lines string[]
---@param ft? string
---@param lnum integer
---@param col? integer 0-based
---@return integer, integer
local function definition_range(lines, ft, lnum, col)
  local fb_sr, fb_er = math.max(1, lnum - 1), math.min(#lines, lnum + 12)
  local lang = (type(ft) == "string" and ft ~= "") and vim.treesitter.language.get_lang(ft) or nil
  if not lang then
    return fb_sr, fb_er
  end
  local ok, node = pcall(function()
    local tree = vim.treesitter.get_string_parser(table.concat(lines, "\n"), lang):parse()[1]
    local c = col or ((lines[lnum] or ""):find("%S") or 1) - 1
    return tree:root():named_descendant_for_range(lnum - 1, c, lnum - 1, c)
  end)
  if not ok or not node then
    return fb_sr, fb_er
  end
  local cur = node
  while cur and not (is_def_fn_node(cur:type()) or is_def_type_node(cur:type())) do
    cur = cur:parent()
  end
  if not cur then
    return fb_sr, fb_er
  end
  local sr0, _, er0 = climb_scope_wrappers(cur):range()
  local sr, er = sr0 + 1, er0 + 1
  if sr < lnum - 3 then
    return fb_sr, fb_er
  end
  er = math.min(er, sr + (is_def_fn_node(cur:type()) and MAX_DEF_FN_LINES or MAX_DEF_TYPE_LINES) - 1, #lines)
  local doc = sr
  while doc > 1 and sr - doc < MAX_DEF_DOC_LINES and (lines[doc - 1] or ""):match("^%s*[%-/#%*]") do
    doc = doc - 1
  end
  return doc, er
end

local function resolve_file_ref(token, root)
  local direct = root .. "/" .. token
  if vim.fn.filereadable(direct) == 1 then
    return direct, token
  end
  local res = vim.system({ "rg", "--files", "-g", "*" .. token .. "*" }, { cwd = root, text = true }):wait()
  if res.code == 0 and res.stdout and res.stdout ~= "" then
    local first = vim.split(vim.trim(res.stdout), "\n", { plain = true, trimempty = true })[1]
    if first then
      return root .. "/" .. first, first
    end
  end
  return nil, nil
end

local function resolve_symbol_ref(sym, root)
  local esc = vim.pesc(sym):gsub("%%", "\\")
  local pat = string.format([[(function\s+([[:alnum:]_]+[.:])?%s\b|def\s+%s\b|class\s+%s\b|interface\s+%s\b|type\s+%s\b|struct\s+%s\b|local\s+function\s+%s\b|const\s+%s\b|fn\s+%s\b)]],
    esc, esc, esc, esc, esc, esc, esc, esc, esc)
  local res = vim.system({ "rg", "--vimgrep", "--no-heading", "-m", "1", "-e", pat }, { cwd = root, text = true }):wait()
  if res.code ~= 0 or not res.stdout or res.stdout == "" then
    return nil
  end
  local line = vim.split(vim.trim(res.stdout), "\n", { plain = true, trimempty = true })[1]
  if not line then
    return nil
  end
  local file, lnum_s = line:match("^(.+):(%d+):%d+:")
  if not file or not lnum_s then
    return nil
  end
  return root .. "/" .. file, file, tonumber(lnum_s)
end

--- Resolve referências explícitas `#arquivo` e `@Simbolo` presentes nas tags `@ai`/`@err`.
---@param tags { text: string }[]
---@param root string
---@param current_rel? string
---@return string?
function M.resolve_explicit_refs(tags, root, current_rel)
  if not tags or #tags == 0 or not root then
    return nil
  end
  local seen = {}
  local blocks = {}
  local chars = 0

  for _, t in ipairs(tags) do
    local txt = t.text or ""
    for file_tok in txt:gmatch("#([%w%._/%-]+)") do
      if #blocks >= MAX_EXPLICIT_REFS or chars >= MAX_REF_CHARS then
        break
      end
      if not seen["f:" .. file_tok] and not prompts.is_rule(file_tok) then
        seen["f:" .. file_tok] = true
        local abs, rel = resolve_file_ref(file_tok, root)
        if abs and rel and rel ~= current_rel then
          local lines = read_file_lines_cached(abs)
          if lines and #lines > 0 then
            local er = math.min(#lines, 40)
            local ft = vim.filetype.match({ filename = abs }) or ""
            local blk = format_snippet_block(rel, 1, er, lines, ft)
            if chars + #blk <= MAX_REF_CHARS then
              chars = chars + #blk
              table.insert(blocks, blk)
            end
          end
        end
      end
    end

    for sym_tok in txt:gmatch("@([%a_][%w_]*)") do
      if #blocks >= MAX_EXPLICIT_REFS or chars >= MAX_REF_CHARS then
        break
      end
      local lower = sym_tok:lower()
      if lower ~= "ai" and lower ~= "err" and lower ~= "test" and not seen["s:" .. sym_tok] then
        seen["s:" .. sym_tok] = true
        local abs, rel, lnum = resolve_symbol_ref(sym_tok, root)
        if abs and rel and lnum then
          local lines = read_file_lines_cached(abs)
          if lines and #lines > 0 then
            local ft = vim.filetype.match({ filename = abs }) or ""
            local sr, er = definition_range(lines, ft, lnum)
            local blk = format_snippet_block(rel, sr, er, lines, ft)
            if chars + #blk <= MAX_REF_CHARS then
              chars = chars + #blk
              table.insert(blocks, blk)
            end
          end
        end
      end
    end
  end

  if #blocks == 0 then
    return nil
  end
  return "referenced context (#file / @symbol):\n" .. table.concat(blocks, "\n")
end

--- Resolve `#arquivo`, `@Simbolo` e regras `#rule` citados em texto livre (palette/chat).
---@param text? string
---@param root string
---@param current_rel? string
---@return string?
function M.inline_refs(text, root, current_rel)
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local parts = {}
  local refs = M.resolve_explicit_refs({ { text = text } }, root, current_rel)
  if refs then
    table.insert(parts, refs)
  end
  local rules = prompts.rules_block(text)
  if rules then
    table.insert(parts, rules)
  end
  return #parts > 0 and table.concat(parts, "\n\n") or nil
end

--- Retorna os ranges ativos do buffer para edição (usado pela resolução de dependências LSP).
---@param buf integer
---@param visual boolean
---@param tags? { lnum: integer, end_lnum?: integer }[]
---@return { start_lnum: integer, end_lnum: integer }[]
function M.active_edit_ranges(buf, visual, tags)
  local line_count = vim.api.nvim_buf_line_count(buf)
  if visual then
    local l1, l2 = M.visual_bounds()
    return { { start_lnum = l1, end_lnum = l2 } }
  end
  if tags and #tags > 0 then
    local ranges = {}
    for _, t in ipairs(tags) do
      table.insert(ranges, M.tag_range(buf, t.lnum, t.end_lnum, line_count))
    end
    return M.merge_ranges(ranges)
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  return { M.tag_range(buf, lnum, lnum, line_count) }
end

local SKIP_IDENT = {
  ["if"] = true, ["then"] = true, ["else"] = true, ["elseif"] = true, ["end"] = true,
  ["for"] = true, ["while"] = true, ["do"] = true, ["return"] = true, ["local"] = true,
  ["function"] = true, ["true"] = true, ["false"] = true, ["nil"] = true, ["null"] = true,
  ["const"] = true, ["let"] = true, ["var"] = true, ["import"] = true, ["export"] = true,
  ["from"] = true, ["async"] = true, ["await"] = true, ["self"] = true, ["this"] = true,
  ["string"] = true, ["number"] = true, ["boolean"] = true, ["void"] = true, ["any"] = true,
}

local function collect_import_candidates(buf, tags, candidates, seen_names)
  local wanted = {}
  for _, t in ipairs(tags or {}) do
    for word in (t.text or ""):gmatch("([%a_][%w_]*)") do
      if #word >= 3 and not SKIP_IDENT[word] then
        wanted[word] = true
      end
    end
  end
  if vim.tbl_isempty(wanted) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  local max_head = math.min(60, line_count)
  local head_lines = vim.api.nvim_buf_get_lines(buf, 0, max_head, false)
  for lnum, line in ipairs(head_lines) do
    local trimmed = vim.trim(line)
    if trimmed:match("^import%s") or trimmed:match("^from%s") or trimmed:match("^use%s") or trimmed:find("require%s*%(") then
      local init = 1
      while true do
        local s, e, word = line:find("([%a_][%w_]*)", init)
        if not s then
          break
        end
        init = e + 1
        if wanted[word] and not seen_names[word] then
          seen_names[word] = true
          table.insert(candidates, { line = lnum - 1, character = s - 1 })
          if #candidates >= 16 then
            return
          end
        end
      end
    end
  end
end

local function collect_candidate_positions(buf, ranges, tags)
  local candidates = {}
  local seen_names = {}
  collect_import_candidates(buf, tags, candidates, seen_names)
  if #candidates >= 16 then
    return candidates
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  for _, r in ipairs(ranges) do
    local sr = math.max(1, r.start_lnum)
    local er = math.min(line_count, r.end_lnum)
    for lnum = sr, er do
      local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
      local trimmed = vim.trim(line)
      if not trimmed:match("^[/%-#;%*]") then
        local init = 1
        while true do
          local s, e, word = line:find("([%a_][%w_]*)", init)
          if not s then
            break
          end
          init = e + 1
          if #word >= 3 and not SKIP_IDENT[word] and not seen_names[word] then
            seen_names[word] = true
            table.insert(candidates, { line = lnum - 1, character = s - 1 })
            if #candidates >= 16 then
              return candidates
            end
          end
        end
      end
    end
  end
  return candidates
end

--- Resolve definições LSP (1-hop `textDocument/definition`) dos símbolos usados no escopo e imports citados nas tags.
---@param buf integer
---@param ranges { start_lnum: integer, end_lnum: integer }[]
---@param root string
---@param cb fun(block?: string)
---@param tags? { text?: string }[]
function M.resolve_lsp_goto_async(buf, ranges, root, cb, tags)
  if not M.has_lsp(buf) or not ranges or #ranges == 0 then
    cb(nil)
    return
  end
  local candidates = collect_candidate_positions(buf, ranges, tags)
  if #candidates == 0 then
    cb(nil)
    return
  end

  local cur_abs = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
  local root_norm = vim.fs.normalize(root)
  local root_prefix = root_norm == "/" and "/" or (root_norm .. "/")
  local uri = vim.uri_from_bufnr(buf)
  local pending = #candidates
  local done = false
  local locs = {}
  local seen_loc = {}

  local function in_active_ranges(lnum_1)
    for _, r in ipairs(ranges) do
      if lnum_1 >= r.start_lnum and lnum_1 <= r.end_lnum then
        return true
      end
    end
    return false
  end

  local function finalize()
    if done then
      return
    end
    done = true
    if #locs == 0 then
      cb(nil)
      return
    end
    local blocks = {}
    local chars = 0
    for _, loc in ipairs(locs) do
      if #blocks >= MAX_GOTO_DEFS or chars >= MAX_GOTO_CHARS then
        break
      end
      local lines = read_file_lines_cached(loc.abs)
      if lines and #lines > 0 then
        local ft = vim.filetype.match({ filename = loc.abs }) or vim.bo[buf].filetype
        local sr, er = definition_range(lines, ft, loc.lnum, loc.col)
        local blk = format_snippet_block(loc.rel, sr, er, lines, ft)
        if chars + #blk <= MAX_GOTO_CHARS then
          chars = chars + #blk
          table.insert(blocks, blk)
        end
      end
    end
    if #blocks == 0 then
      cb(nil)
    else
      cb("dependencies (1-hop LSP definitions):\n" .. table.concat(blocks, "\n"))
    end
  end

  vim.defer_fn(finalize, LSP_GOTO_TIMEOUT_MS)

  for _, pos in ipairs(candidates) do
    local params = {
      textDocument = { uri = uri },
      position = pos,
    }
    vim.lsp.buf_request_all(buf, "textDocument/definition", params, function(results)
      if done then
        return
      end
      for _, res in pairs(results or {}) do
        local items = res.result
        if items then
          if items.uri or items.targetUri then
            items = { items }
          end
          for _, item in ipairs(items) do
            local target_uri = item.targetUri or item.uri
            local range = item.targetSelectionRange or item.targetRange or item.range
            if target_uri and range and range.start then
              local abs = vim.fs.normalize(vim.uri_to_fname(target_uri))
              local lnum_1 = range.start.line + 1
              local is_same_in_scope = (abs == cur_abs and in_active_ranges(lnum_1))
              if not is_same_in_scope and vim.startswith(abs, root_prefix) and not abs:find("node_modules", 1, true) then
                local key = abs .. ":" .. lnum_1
                if not seen_loc[key] then
                  seen_loc[key] = true
                  local rel = vim.fs.relpath(root_norm, abs) or abs
                  table.insert(locs, { abs = abs, rel = rel, lnum = lnum_1, col = range.start.character })
                end
              end
            end
          end
        end
      end
      pending = pending - 1
      if pending <= 0 then
        finalize()
      end
    end)
  end
end

return M
