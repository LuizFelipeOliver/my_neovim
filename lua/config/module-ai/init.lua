local acp = require("config.module-ai.acp")
local hud = require("config.module-ai.hud")
local prompts = require("config.module-ai.prompts")
local palette = require("config.module-ai.palette")
local providers = require("config.module-ai.providers")
local file_nav = require("config.ui.file_nav")
local tags = require("config.module-ai.tags")
local context = require("config.module-ai.context")
local runner = require("config.module-ai.runner")
local diff = require("config.module-ai.diff")
local chat = require("config.module-ai.chat")
local history = require("config.module-ai.history")

local M = {
  acp = acp,
  hud = hud,
  prompts = prompts,
  palette = palette,
  providers = providers,
  file_nav = file_nav,
  tags = tags,
  context = context,
  runner = runner,
  diff = diff,
  chat = chat,

  clear_target_marks = tags.clear_target_marks,
  mark_targets = tags.mark_targets,
  insert_tag = tags.insert_tag,
  scan_tags = tags.scan_tags,
  scan_project_tags = tags.scan_project_tags,
  open_project_tags = tags.open_project_tags,

  build_edit_context = context.build_edit_context,
  build_test_context = context.build_test_context,

  statusline = runner.statusline,
  run = runner.run,
  find_file = runner.find_file,
  run_project_batch = runner.run_project_batch,
  run_skill = runner.run_skill,
}

vim.api.nvim_create_user_command("AiSkill", function(cmd_opts)
  local root = acp.root()
  local buf = vim.api.nvim_get_current_buf()
  local rel = context.rel_path(root, buf)
  local ref = cmd_opts.range == 2 and string.format("%s:%d-%d", rel, cmd_opts.line1, cmd_opts.line2) or rel
  local line_0 = cmd_opts.range == 2 and (cmd_opts.line2 - 1) or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  local run_opts = { buf = buf, line_0 = line_0, ref = ref, root = root }

  if cmd_opts.fargs[1] then
    local extra = table.concat(vim.list_slice(cmd_opts.fargs, 2), " ")
    runner.run_skill(cmd_opts.fargs[1], extra, run_opts)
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
      runner.run_skill(choice.name, nil, run_opts)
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
    prompt = "Trocar AI provider (atual: " .. (providers.current() and providers.current().name or "none") .. "):",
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
  local cur = providers.current()
  if not cur then
    vim.notify("[ai] Nenhum provider configurado (:AiSwitch)", vim.log.levels.WARN)
    return
  end
  acp.stop()
  vim.notify("[ai] Worker ACP reiniciado (" .. cur.name .. ")")
end, { desc = "AI: reiniciar worker ACP" })

vim.api.nvim_create_user_command("AiTags", function()
  tags.open_project_tags()
end, { desc = "AI: listar tags @ai/@err do projeto na quickfix" })

vim.api.nvim_create_user_command("AiBatch", function()
  runner.run_project_batch()
end, { desc = "AI: executar tags @ai/@err do projeto em lote" })

vim.api.nvim_create_user_command("AiReview", function()
  diff.review_next()
end, { desc = "AI: revisar diffs editáveis pendentes" })

vim.api.nvim_create_user_command("AiChat", function(cmd_opts)
  if cmd_opts.args ~= "" then
    chat.ask(nil, cmd_opts.args)
  else
    chat.open()
  end
end, { nargs = "*", desc = "AI: abrir sessão livre de pesquisa" })

vim.api.nvim_create_user_command("AiChatNew", function()
  chat.reset()
end, { desc = "AI: reiniciar sessão livre de pesquisa" })

vim.api.nvim_create_user_command("AiHistory", function()
  history.open()
end, { desc = "AI: reabrir resultados recentes (quickfix/respostas)" })

vim.keymap.set("n", "<leader>at", function() tags.insert_tag("@ai") end, { desc = "AI: inserir comentário @ai" })
vim.keymap.set("n", "<leader>ae", function() runner.run_edit_prompt("generate-pseudocode", false) end, { desc = "AI: executar tags @ai / pseudocode" })
vim.keymap.set("x", "<leader>ae", function() runner.run_edit_prompt("generate-pseudocode", true) end, { desc = "AI: executar seleção" })
vim.keymap.set("n", "<leader>aE", runner.run_project_batch, { desc = "AI: executar tags @ai do projeto (batch)" })
vim.keymap.set("n", "<leader>av", diff.review_next, { desc = "AI: revisar diff editável pendente" })
vim.keymap.set("n", "<leader>ac", function() chat.open() end, { desc = "AI: sessão livre (pesquisa/chat)" })
vim.keymap.set("n", "<leader>ah", history.open, { desc = "AI: histórico de resultados" })
vim.keymap.set("n", "<leader>ap", function() runner.open_palette(false) end, { desc = "AI: command palette" })
vim.keymap.set("x", "<leader>ap", function() runner.open_palette(true) end, { desc = "AI: command palette (seleção)" })
vim.keymap.set("n", "<leader>ad", function() runner.send_diagnostics(false) end, { desc = "AI: corrigir diagnostics (ERROR/WARN)" })
vim.keymap.set("x", "<leader>ad", function() runner.send_diagnostics(true) end, { desc = "AI: corrigir diagnostics seleção" })
vim.keymap.set("n", "<leader>ao", hud.expand, { desc = "AI: abrir/fechar painel" })
vim.keymap.set("n", "<leader>ax", function()
  tags.clear_target_marks(0)
  hud.clear(function() acp.cancel() end)
end, { desc = "AI: fechar/cancelar HUD" })
vim.keymap.set("n", "<leader>ar", function()
  local root = acp.root()
  local rel = vim.bo[0].buftype == "" and vim.api.nvim_buf_get_name(0) ~= "" and context.rel_path(root, 0) or nil
  acp.new_session(root, nil, rel)
end, { desc = "AI: nova sessão ACP" })
vim.keymap.set("n", "<leader>fa", runner.open_find_palette, { desc = "Find file (AI)" })

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("ModuleAiLifecycle", { clear = true }),
  callback = acp.stop_all,
})

return M
