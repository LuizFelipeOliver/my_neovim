local acp = require("config.module-ai.acp")
local hud = require("config.module-ai.hud")
local prompts = require("config.module-ai.prompts")
local palette = require("config.module-ai.palette")
local providers = require("config.module-ai.providers")
local file_nav = require("config.ui.file_nav")
local tags_mod = require("config.module-ai.tags")
local ctx_mod = require("config.module-ai.context")
local diff = require("config.module-ai.diff")
local history = require("config.module-ai.history")

local M = {}

--- Abre o primeiro alvo `path:line` na janela principal, envia todos para a quickfix (se > 1) e registra no histórico.
---@param targets { raw: string, path: string, lnum?: integer, col?: integer, desc?: string }[]
---@param root string
---@param target_win integer
---@param title string
---@return boolean opened
local function jump_to_targets(targets, root, target_win, title)
  if #targets == 0 or not file_nav.open(targets[1].raw, { root = root, target_win = target_win }) then
    return false
  end
  local qf_items = {}
  for _, t in ipairs(targets) do
    table.insert(qf_items, { filename = t.path, lnum = t.lnum or 1, col = t.col or 1, text = t.desc or t.raw })
  end
  history.push({ kind = "qf", title = title, items = qf_items, root = root })
  if #targets > 1 then
    vim.fn.setqflist({}, " ", { title = title, items = qf_items })
    vim.notify(string.format("[ai] +%d relacionado(s) na quickfix (]q / :copen)", #targets - 1), vim.log.levels.INFO)
  end
  return true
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
  local cur = providers.current()
  if not cur then
    return "AI:none", false
  end
  local prov = cur.name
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
  local pending_diff_n = diff.pending_count()
  if pending_diff_n > 0 then
    table.insert(parts, "Δ" .. pending_diff_n)
  end
  if info.busy then
    table.insert(parts, "●")
  end
  if info.turns and info.turns > 0 then
    table.insert(parts, string.format("%d/%d", info.turns, info.max_turns or 6))
  end
  return table.concat(parts, " "), info.busy == true
end

--- Executa um prompt via ACP exibindo telemetria no HUD inline ou no painel flutuante.
---@param opts { text: string, buf?: integer, line_0?: integer, label?: string, mode?: "edit"|"answer", root?: string, file?: string, fresh?: boolean, prompt_key?: string, effort?: "low"|"medium"|"high"|"xhigh", on_complete?: fun(err?: table) }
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
      if mode == "answer" and not err and card.text ~= "" then
        history.push({ kind = "answer", title = opts.label or "answer", text = card.text, root = opts.root })
      end
      if opts.on_complete then
        opts.on_complete(err)
      end
    end,
  }, { root = opts.root, file = opts.file, fresh = opts.fresh, prompt_key = opts.prompt_key, effort = opts.effort })
  return card
end

--- Busca semântica via IA pelo(s) arquivo(s) correspondentes à descrição.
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
  if ctx_mod.is_warm_session(root, "__find__", "find-file") then
    text = "query: "
      .. clean_query
      .. "\n(Locate where this rule/logic is implemented via rg -in; reply ONLY with 1-4 ranked `path:line | short reason` lines, or `NONE | logic not found in repository`.)"
  else
    local files_ctx = ctx_mod.repo_files_context(root)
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
      if jump_to_targets(targets, root, target_win, "AI Find: " .. clean_query) then
        card:dismiss()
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
  }, { root = root, file = "__find__", prompt_key = "find-file", effort = "low" })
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
        loaded_by_rel[ctx_mod.rel_path(root, b)] = b
      end
    end
  end

  local items, err = tags_mod.scan_project_tags(root)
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

  if #file_order > tags_mod.MAX_BATCH_FILES then
    vim.notify("[ai] Muitos arquivos com @ai/@err (" .. #file_order .. "); revise com :AiTags", vim.log.levels.WARN)
    tags_mod.open_project_tags(root)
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
  vim.list_extend(out, ctx_mod.env_hints(root, ft, single_buf))
  local budget = { lines = ctx_mod.MAX_INLINE_LINES, chars = ctx_mod.MAX_INLINE_CHARS }
  local orig_by_rel = {}
  for _, rel in ipairs(file_order) do
    local abs_path = root .. "/" .. rel
    orig_by_rel[rel] = diff.read_disk_lines(abs_path)
    table.insert(out, "file: " .. rel)
    local b = loaded_by_rel[rel]
    local line_count = b and vim.api.nvim_buf_line_count(b) or nil
    local file_ranges = {}
    for _, t in ipairs(by_file[rel]) do
      idx = idx + 1
      table.insert(out, ctx_mod.format_tag_target(b, t.lnum, t.text, { index = idx, total = total }))
      if b and line_count then
        table.insert(file_ranges, ctx_mod.tag_range(b, t.lnum, t.end_lnum, line_count))
      end
    end
    local refs_block = ctx_mod.resolve_explicit_refs(by_file[rel], root, rel)
    if refs_block then
      table.insert(out, refs_block)
    end
    if b and #file_ranges > 0 then
      local merged = ctx_mod.merge_ranges(file_ranges)
      local diags = ctx_mod.scope_diagnostics(b, merged)
      if diags then
        table.insert(out, diags)
      end
      local snippet = ctx_mod.extract_buf_snippets(b, merged, vim.bo[b].filetype, budget)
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
    on_complete = function(done_err)
      if done_err then
        return
      end
      local queued = 0
      for _, rel in ipairs(file_order) do
        local abs_path = root .. "/" .. rel
        local orig_lines = orig_by_rel[rel]
        local prop_lines = diff.read_disk_lines(abs_path)
        if orig_lines and prop_lines and not diff.lines_equal(orig_lines, prop_lines) then
          pcall(vim.fn.writefile, orig_lines, abs_path)
          local b = loaded_by_rel[rel]
          if b and vim.api.nvim_buf_is_valid(b) then
            vim.api.nvim_buf_call(b, function()
              vim.cmd("silent! checktime")
            end)
          end
          diff.enqueue({
            rel = rel,
            abs_path = abs_path,
            orig_buf = b,
            orig_lines = orig_lines,
            proposed_lines = prop_lines,
          })
          queued = queued + 1
        end
      end
      vim.cmd("redrawstatus")
      if queued > 0 then
        vim.notify(
          string.format("[ai] Batch pronto: %d diff(s) para revisar (<leader>av ou :AiReview)", queued),
          vim.log.levels.INFO
        )
      end
    end,
  })
end

function M.run_edit_prompt(name, visual, rerun_opts)
  rerun_opts = rerun_opts or {}
  local root = acp.root()
  local buf = vim.api.nvim_get_current_buf()
  local abs_path = vim.api.nvim_buf_get_name(buf)
  if abs_path == "" then
    vim.notify("[ai] Salve o arquivo primeiro — o agente lê do disco", vim.log.levels.WARN)
    return
  end
  if vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
  local rel = ctx_mod.rel_path(root, buf)
  local orig_lines = rerun_opts.orig_lines or diff.read_disk_lines(abs_path)
  local before_errors = ctx_mod.error_counts(buf)
  local ctx, line_0, tags = ctx_mod.build_edit_context(root, buf, visual)
  local active_ranges = ctx_mod.active_edit_ranges(buf, visual, tags)

  local function stage_editable_diff()
    if not orig_lines then
      return
    end
    local prop_lines = diff.read_disk_lines(abs_path)
    if not prop_lines or diff.lines_equal(orig_lines, prop_lines) then
      return
    end
    pcall(vim.fn.writefile, orig_lines, abs_path)
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_call(buf, function()
        vim.cmd("silent! checktime")
      end)
    end
    diff.open({
      rel = rel,
      abs_path = abs_path,
      orig_buf = buf,
      orig_lines = orig_lines,
      proposed_lines = prop_lines,
      ft = vim.bo[buf].filetype,
      on_accept = function()
        tags_mod.clear_target_marks(buf)
      end,
      on_rerun = function(edited_lines)
        pcall(vim.fn.writefile, edited_lines, abs_path)
        if vim.api.nvim_buf_is_valid(buf) then
          vim.api.nvim_buf_call(buf, function()
            vim.cmd("silent! checktime")
          end)
        end
        M.run_edit_prompt(name, false, { orig_lines = orig_lines })
      end,
    })
  end

  local function dispatch(prompt_ctx, target_tags, retry_count, retry_tag)
    local text, err
    if ctx_mod.is_warm_session(root, rel, name) then
      local tag_rules = prompts.rules_block(prompt_ctx)
      text = prompt_ctx .. (tag_rules and ("\n\n" .. tag_rules) or "") .. "\n\nFollow the same editing rules from earlier in this session."
    else
      text, err = prompts.build(name, prompt_ctx, vim.bo[buf].filetype)
    end
    if not text then
      vim.notify("[ai] " .. err, vim.log.levels.ERROR)
      return
    end
    if target_tags and #target_tags > 0 then
      tags_mod.mark_targets(buf, target_tags, retry_count > 0 and "retry" or "running")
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
      effort = retry_count == 0 and "low" or nil,
      on_complete = function(done_err)
        if done_err or not vim.api.nvim_buf_is_valid(buf) then
          tags_mod.clear_target_marks(buf)
          return
        end
        if target_tags and #target_tags > 0 then
          local remaining = tags_mod.scan_tags(buf)
          if #remaining > 0 then
            if retry_count < 1 then
              local header = string.format(
                "The previous edit left %d @ai/@err target(s) unresolved. You MUST implement ALL %d remaining targets and convert/remove EVERY @ai/@err tag before replying OK:",
                #remaining,
                #remaining
              )
              local retry_ctx = ctx_mod.format_edit_targets(rel, buf, remaining, header, root)
              dispatch(retry_ctx, remaining, retry_count + 1, "retry")
            else
              tags_mod.mark_targets(buf, remaining, "pending")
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
              stage_editable_diff()
            end
            return
          end
          tags_mod.clear_target_marks(buf)
        end

        if retry_count >= 1 or not ctx_mod.has_lsp(buf) then
          stage_editable_diff()
          return
        end
        ctx_mod.wait_new_lsp_errors(buf, before_errors, function(new_errs)
          if #new_errs == 0 or not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].modified then
            stage_editable_diff()
            return
          end
          local info = acp.session_info(root)
          if info and info.busy then
            stage_editable_diff()
            return
          end
          dispatch(ctx_mod.format_lsp_error_retry(rel, buf, new_errs, root), nil, retry_count + 1, "lsp-fix")
        end)
      end,
    })
  end

  ctx_mod.resolve_lsp_goto_async(buf, active_ranges, root, function(deps_block)
    local final_ctx = deps_block and (ctx .. "\n" .. deps_block) or ctx
    dispatch(final_ctx, tags, 0)
  end, tags)
end

--- Executa uma skill `navigate` (resposta `path:line | motivo`) e envia os alvos para a quickfix.
---@param skill_name string
---@param built string
---@param buf integer
---@param line_0 integer
---@param root string
local function run_navigate_skill(skill_name, built, buf, line_0, root)
  local target_win = vim.api.nvim_get_current_win()
  local card = hud.start(buf, line_0, { label = skill_name })
  local reply = ""
  acp.send(built, {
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
      if jump_to_targets(file_nav.extract_targets(reply, root), root, target_win, "AI " .. skill_name) then
        card:dismiss()
        return
      end
      card:finish(nil)
      vim.notify("[ai] " .. skill_name .. ": " .. vim.trim(reply), vim.log.levels.INFO)
    end,
  }, { root = root, file = "__nav__", fresh = true, prompt_key = skill_name })
end

--- Executa uma skill de `prompts/skill/*.md` com contexto opcional.
---@param skill_name string
---@param extra? string
---@param opts? { buf?: integer, line_0?: integer, ref?: string, root?: string }
function M.run_skill(skill_name, extra, opts)
  opts = opts or {}
  local mode = prompts.skill_mode(skill_name)

  local root = opts.root or acp.root()
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if mode == "edit" and vim.api.nvim_buf_get_name(buf) ~= "" and vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
  local line_0 = opts.line_0 or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  local is_repo_skill = (skill_name == "create-agents" or skill_name == "clickup")
  local base_ctx = skill_name == "write-tests"
    and ctx_mod.build_test_context(root, buf, line_0, opts.ref)
    or (skill_name == "create-agents" and "" or (opts.ref or ctx_mod.rel_path(root, buf)))
  local payload = base_ctx ~= ""
    and (base_ctx .. ((extra and extra ~= "") and ("\n" .. extra) or ""))
    or (extra or "")
  local skill_ft = (mode == "edit" and not is_repo_skill) and vim.bo[buf].filetype or nil
  local built, err = prompts.build_skill(skill_name, payload, skill_ft)
  if not built then
    vim.notify("[ai] " .. err, vim.log.levels.ERROR)
    return
  end

  if mode == "navigate" then
    run_navigate_skill(skill_name, built, buf, line_0, root)
    return
  end

  M.run({
    text = built,
    buf = buf,
    line_0 = line_0,
    label = skill_name,
    mode = mode,
    root = root,
    file = mode == "edit" and ctx_mod.rel_path(root, buf) or nil,
    fresh = skill_name == "create-agents",
  })
end

function M.open_palette(visual)
  local root = acp.root()
  local ref, line_0 = ctx_mod.selection_ref(visual)
  local buf = vim.api.nvim_get_current_buf()
  local file = (vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) ~= "") and ctx_mod.rel_path(root, buf) or nil
  palette.open({
    ref = ref,
    root = root,
    actions = {
      {
        name = "diagnostics",
        label = "Corrigir diagnostics (ERROR/WARN)",
        run = function()
          M.send_diagnostics(visual)
        end,
      },
      {
        name = "new-session",
        label = "Nova sessão ACP / Restart",
        run = function()
          acp.new_session(root, nil, file)
        end,
      },
    },
    on_submit = function(text, skill_name)
      if skill_name then
        M.run_skill(skill_name, text, { buf = buf, line_0 = line_0, ref = ref, root = root })
        return
      end
      M.run({
        text = ctx_mod.build_palette_answer_prompt(root, buf, ref, line_0, text),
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

function M.open_find_palette()
  palette.open({
    ref = vim.fs.basename(acp.root()),
    root = acp.root(),
    title_tag = "find-file",
    allow_skills = false,
    on_submit = function(text)
      M.find_file(text)
    end,
  })
end

function M.send_diagnostics(visual)
  local l1, l2
  if visual then
    l1, l2 = ctx_mod.visual_bounds()
  end
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) ~= "" and vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
  local diags = vim.diagnostic.get(buf)
  local root = acp.root()
  local rel = ctx_mod.rel_path(root, buf)
  local ft = vim.bo[buf].filetype
  local line_count = vim.api.nvim_buf_line_count(buf)
  local lines = {
    "Fix ONLY the listed LSP diagnostics in "
      .. rel
      .. " with the smallest direct change (do NOT refactor surrounding code, invent unverified symbols, call read_file on ranges already shown below, or run shell commands when lsp: active):",
  }
  local diag_ranges = {}
  local count = 0
  for _, d in ipairs(diags) do
    local in_range = not visual or (d.lnum >= l1 - 1 and d.lnum <= l2 - 1)
    if in_range and d.severity <= vim.diagnostic.severity.WARN then
      count = count + 1
      local lnum = d.lnum + 1
      table.insert(diag_ranges, {
        start_lnum = math.max(1, lnum - ctx_mod.FALLBACK_CONTEXT_LINES),
        end_lnum = math.min(line_count, lnum + ctx_mod.FALLBACK_CONTEXT_LINES),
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
  vim.list_extend(lines, ctx_mod.env_hints(root, ft, buf))
  local lang_rules = prompts.load_lang(ft)
  if lang_rules then
    table.insert(lines, "Language rules (" .. ft .. "):\n" .. lang_rules)
  end
  local snippet = ctx_mod.extract_buf_snippets(buf, diag_ranges, ft)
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
    effort = "low",
  })
end

return M
