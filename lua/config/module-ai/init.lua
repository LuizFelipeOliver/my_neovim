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

--- Varre o buffer em busca de anotações `@ai` e `@err`.
---@param buf integer
---@return { lnum: integer, text: string }[]
function M.scan_tags(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local tags = {}
  for i, line in ipairs(lines) do
    if line:find("@ai%f[%W]") or line:find("@err%f[%W]") then
      table.insert(tags, { lnum = i, text = vim.trim(line) })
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

local function is_scope_node(node_type)
  return node_type:find("function") ~= nil
    or node_type:find("method") ~= nil
    or node_type == "func_literal"
    or node_type:find("^class_") ~= nil
    or node_type == "impl_item"
end

--- Retorna o intervalo (1-based inclusivo) da função/bloco Treesitter ao redor de `lnum_1`.
---@param buf integer
---@param lnum_1 integer
---@return integer?, integer?
local function ts_enclosing_range(buf, lnum_1)
  local ok_p, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok_p or not parser then
    return nil, nil
  end
  pcall(function()
    parser:parse()
  end)

  local line = vim.api.nvim_buf_get_lines(buf, lnum_1 - 1, lnum_1, false)[1] or ""
  local col = (line:find("%S") or 1) - 1
  local ok_n, node = pcall(vim.treesitter.get_node, { bufnr = buf, pos = { lnum_1 - 1, col } })
  if not ok_n or not node then
    return nil, nil
  end

  local cur = node
  while cur do
    if is_scope_node(cur:type()) then
      local sr, _, er = cur:range()
      return math.min(sr + 1, lnum_1), math.max(er + 1, lnum_1)
    end
    cur = cur:parent()
  end

  -- Comentário @ai logo acima de uma função/declaração (até 2 linhas abaixo)
  local sib = node:next_named_sibling()
  if sib and is_scope_node(sib:type()) then
    local sr, _, er = sib:range()
    if sr <= lnum_1 + 1 then
      return math.min(sr + 1, lnum_1), math.max(er + 1, lnum_1)
    end
  end
  return nil, nil
end

local function format_tag_target(buf, lnum, text)
  local sr, er
  if buf then
    sr, er = ts_enclosing_range(buf, lnum)
  end
  if sr and er then
    return string.format("- L%d (scope L%d-%d): %s", lnum, sr, er, text)
  end
  return string.format("- L%d: %s", lnum, text)
end

--- Monta contexto enxuto para modo `edit`: seleção > tags `@ai`/`@err` > `git diff` > arquivo.
---@param root string
---@param buf integer
---@param visual boolean
---@return string, integer
function M.build_edit_context(root, buf, visual)
  if visual then
    return selection_ref(true)
  end
  local rel = rel_path(root, buf)
  local cursor_line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local tags = M.scan_tags(buf)
  if #tags > 0 then
    local out = {
      "file: " .. rel,
      "targets (read only these ranges; add ~10 lines context when no scope is given; implement and convert/remove @ai/@err tags):",
    }
    for _, t in ipairs(tags) do
      table.insert(out, format_tag_target(buf, t.lnum, t.text))
    end
    return table.concat(out, "\n"), cursor_line_0
  end
  local ranges = git_diff_ranges(root, rel)
  if ranges then
    return string.format("file: %s\nmodified ranges (read only these ranges): %s", rel, ranges), cursor_line_0
  end
  return "file: " .. rel, cursor_line_0
end

local MAX_BATCH_FILES = 15
local PROJECT_TAG_PATTERN = [[^\s*(//|--|#|/\*|\*|<!--|;).*(^|[^[:alnum:]_])@(ai|err)\b]]

--- Varre comentários com `@ai` / `@err` no projeto via `rg` (0 tokens de busca).
---@param root? string
---@return { file: string, lnum: integer, col: integer, text: string }[]?, string?
function M.scan_project_tags(root)
  root = acp.root(root)
  local res = vim.system({ "rg", "--vimgrep", "--no-heading", "-e", PROJECT_TAG_PATTERN }, { cwd = root, text = true }):wait()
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

  local out = {
    "targets (multi-file; read only these ranges; add ~10 lines context when no scope is given; implement and convert/remove @ai/@err tags):",
  }
  for _, rel in ipairs(file_order) do
    table.insert(out, "file: " .. rel)
    local b = loaded_by_rel[rel]
    for _, t in ipairs(by_file[rel]) do
      table.insert(out, format_tag_target(b, t.lnum, t.text))
    end
  end

  local ft = #file_order == 1 and loaded_by_rel[file_order[1]] and vim.bo[loaded_by_rel[file_order[1]]].filetype or nil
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

--- Texto compacto e estado ocupado para statusline (sem I/O de disco após cache por buffer).
---@return string text, boolean busy
function M.statusline()
  local prov = providers.current().name
  local info = acp.session_info(cached_root(0))
  if not info then
    return "AI:" .. prov, false
  end
  local parts = { "AI:" .. info.provider }
  if info.busy then
    table.insert(parts, "●")
  end
  if info.turns and info.turns > 0 then
    table.insert(parts, string.format("%d/%d", info.turns, info.max_turns or 6))
  end
  return table.concat(parts, " "), info.busy == true
end

--- Executa um prompt via ACP exibindo telemetria no HUD inline ou no painel flutuante.
---@param opts { text: string, buf?: integer, line_0?: integer, label?: string, mode?: "edit"|"answer", root?: string, file?: string, fresh?: boolean }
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
        vim.cmd("silent! checktime")
      end
      card:finish(err)
    end,
  }, { root = opts.root, file = opts.file, fresh = opts.fresh })
  return card
end

--- Pergunta à IA qual arquivo corresponde à descrição e redireciona o editor direto para ele.
---@param query string
function M.find_file(query)
  local clean_query = vim.trim(query or "")
  if clean_query == "" then
    vim.notify("[ai] Informe o que você procura", vim.log.levels.WARN)
    return
  end
  local text, err = prompts.build("find-file", clean_query)
  if not text then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end

  local root = acp.root()
  local buf = vim.api.nvim_get_current_buf()
  local line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local target_win = vim.api.nvim_get_current_win()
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
      local target = file_nav.extract_target(reply)
      if target and file_nav.open(target, { root = root, target_win = target_win }) then
        card:dismiss()
        return
      end
      card:finish(nil)
      vim.notify("[ai] Não foi possível abrir o arquivo sugerido: " .. vim.trim(reply), vim.log.levels.WARN)
    end,
  }, { root = root })
end

local function run_edit_prompt(name, visual)
  local root = acp.root()
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) == "" then
    vim.notify("[ai] Salve o arquivo primeiro — o agente lê do disco", vim.log.levels.WARN)
    return
  end
  local ctx, line_0 = M.build_edit_context(root, buf, visual)
  local text, err = prompts.build(name, ctx, vim.bo[buf].filetype)
  if not text then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end
  M.run({
    text = text,
    buf = buf,
    line_0 = line_0,
    label = name,
    mode = "edit",
    root = root,
    file = rel_path(root, buf),
  })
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
  if ref and ref:find(":%d+%-%d+$") then
    return "target: " .. ref
  end
  local rel = rel_path(root, buf)
  local tags = scan_test_tags(buf)
  if #tags > 0 then
    local out = {
      "file: " .. rel,
      "targets (read only these ranges; add ~10 lines context when no scope is given; write tests covering every @test note and remove resolved @test comments):",
    }
    for _, t in ipairs(tags) do
      table.insert(out, format_tag_target(buf, t.lnum, t.text))
    end
    return table.concat(out, "\n")
  end
  local sr, er = ts_enclosing_range(buf, line_0 + 1)
  if sr and er then
    return string.format("file: %s\ntarget scope: L%d-%d", rel, sr, er)
  end
  return "file: " .. rel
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

local function open_palette(visual)
  local root = acp.root()
  local ref, line_0 = selection_ref(visual)
  local buf = vim.api.nvim_get_current_buf()
  palette.open({
    ref = ref,
    on_submit = function(text, skill_name)
      if skill_name then
        M.run_skill(skill_name, text, { buf = buf, line_0 = line_0, ref = ref, root = root })
        return
      end
      M.run({
        text = ref .. (text ~= "" and ("\n" .. text) or ""),
        buf = buf,
        line_0 = line_0,
        label = ref,
        mode = "answer",
        root = root,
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
  local diags = vim.diagnostic.get(0)
  local root = acp.root()
  local lines = { "Corrija os diagnostics em " .. rel_path(root, 0) .. ":" }
  local count = 0
  for _, d in ipairs(diags) do
    local in_range = not visual or (d.lnum >= l1 - 1 and d.lnum <= l2 - 1)
    if in_range and d.severity <= vim.diagnostic.severity.WARN then
      count = count + 1
      table.insert(
        lines,
        string.format("%s %d:%d: %s", vim.diagnostic.severity[d.severity], d.lnum + 1, d.col + 1, (d.message:gsub("%s+", " ")))
      )
    end
  end
  if count == 0 then
    vim.notify("[ai] Sem ERROR/WARN diagnostics neste escopo", vim.log.levels.INFO)
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  M.run({
    text = table.concat(lines, "\n"),
    buf = buf,
    line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1,
    label = "diagnostics",
    mode = "edit",
    root = root,
    file = rel_path(root, buf),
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
vim.keymap.set("n", "<leader>ax", function() hud.clear(function() acp.cancel() end) end, { desc = "AI: fechar/cancelar HUD" })
vim.keymap.set("n", "<leader>ar", function() acp.new_session() end, { desc = "AI: nova sessão ACP" })
vim.keymap.set("n", "<leader>fa", open_find_palette, { desc = "Find file (AI)" })

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("ModuleAiLifecycle", { clear = true }),
  callback = acp.stop_all,
})

return M