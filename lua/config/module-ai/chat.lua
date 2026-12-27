local acp = require("config.module-ai.acp")
local palette = require("config.module-ai.palette")
local providers = require("config.module-ai.providers")
local context = require("config.module-ai.context")

local M = {}

local CHAT_KEY = "__chat__"
local sessions = {}

local function split_lines(s)
  return vim.split((tostring(s or ""):gsub("\r\n", "\n"):gsub("\r", "\n")), "\n", { plain = true })
end

local function one_line(s)
  return (tostring(s or ""):gsub("[\r\n]+", " "))
end

local function get_state(root)
  if not sessions[root] then
    sessions[root] = {
      turns = {},
      sid = nil,
      buf = nil,
      win = nil,
    }
  end
  return sessions[root]
end

local function render(root)
  local st = get_state(root)
  if not (st.buf and vim.api.nvim_buf_is_valid(st.buf)) then
    return
  end
  local prov = providers.current()
  local info = acp.session_info(root, CHAT_KEY)
  local max_t = (info and info.max_turns) or 6
  local counter = #st.turns > 0 and string.format(" [%d/%d]", #st.turns, max_t) or ""
  local lines = {
    string.format("# ◈ %s · Sessão Livre (%s)%s", prov and prov.label or "AI", vim.fs.basename(root), counter),
    "_Atalhos: `a` ou `<CR>` perguntar · `R` nova sessão · `q` fechar_",
    "",
  }
  if #st.turns == 0 then
    table.insert(lines, "_Nenhuma pergunta ainda. Pressione `a` ou `<CR>` para começar._")
  else
    for _, t in ipairs(st.turns) do
      table.insert(lines, "---")
      table.insert(lines, "### Você")
      vim.list_extend(lines, split_lines(t.prompt))
      table.insert(lines, "")
      local status = t.done and (t.err and "ERRO" or "✓") or "⏳"
      table.insert(lines, "### AI " .. status)
      if #t.tools > 0 then
        for _, tl in ipairs(t.tools) do
          table.insert(lines, string.format("- `%s` %s", tl.status or "run", one_line(tl.title or tl.kind or "tool")))
        end
        table.insert(lines, "")
      end
      if t.err then
        vim.list_extend(lines, split_lines(t.err.message or t.err))
      elseif t.reply ~= "" then
        vim.list_extend(lines, split_lines(t.reply))
      elseif not t.done then
        table.insert(lines, "_Pensando..._")
      end
      table.insert(lines, "")
    end
  end

  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
  vim.bo[st.buf].modifiable = false

  if st.win and vim.api.nvim_win_is_valid(st.win) then
    local last = vim.api.nvim_buf_line_count(st.buf)
    pcall(vim.api.nvim_win_set_cursor, st.win, { last, 0 })
  end
end

local function ensure_window(root)
  local st = get_state(root)
  if not (st.buf and vim.api.nvim_buf_is_valid(st.buf)) then
    st.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[st.buf].filetype = "markdown"
    vim.bo[st.buf].buftype = "nofile"
    vim.bo[st.buf].bufhidden = "hide"
    vim.bo[st.buf].modifiable = false
    pcall(vim.api.nvim_buf_set_name, st.buf, "ai://chat/" .. vim.fs.basename(root))

    vim.keymap.set("n", "a", function() M.ask(root) end, { buffer = st.buf, nowait = true, desc = "AI Chat: perguntar" })
    vim.keymap.set("n", "<CR>", function() M.ask(root) end, { buffer = st.buf, nowait = true, desc = "AI Chat: perguntar" })
    vim.keymap.set("n", "R", function() M.reset(root) end, { buffer = st.buf, nowait = true, desc = "AI Chat: nova sessão" })
    vim.keymap.set("n", "q", function()
      if st.win and vim.api.nvim_win_is_valid(st.win) then
        vim.api.nvim_win_close(st.win, true)
        st.win = nil
      end
    end, { buffer = st.buf, nowait = true, desc = "AI Chat: fechar" })
  end

  if st.win and vim.api.nvim_win_is_valid(st.win) then
    vim.api.nvim_set_current_win(st.win)
  else
    vim.cmd("botright vsplit")
    st.win = vim.api.nvim_get_current_win()
    local width = math.max(52, math.floor(vim.o.columns * 0.38))
    vim.api.nvim_win_set_width(st.win, width)
    vim.api.nvim_win_set_buf(st.win, st.buf)
    vim.wo[st.win].wrap = true
    vim.wo[st.win].linebreak = true
  end
  render(root)
end

--- Envia uma pergunta para a sessão livre de pesquisa.
---@param root? string
---@param initial_text? string
function M.ask(root, initial_text)
  root = acp.root(root)
  local function submit(text)
    local clean = vim.trim(text or "")
    if clean == "" then
      return
    end
    local st = get_state(root)
    local info = acp.session_info(root, CHAT_KEY)
    local max_t = (info and info.max_turns) or 6
    local hit_limit = (#st.turns >= max_t) or (info ~= nil and info.turns >= max_t)
    local lost_sid = st.sid ~= nil and (not info or info.sid ~= st.sid)
    local reset_now = #st.turns > 0 and (hit_limit or lost_sid)
    if reset_now then
      st.turns = {}
      st.sid = nil
      if hit_limit then
        vim.notify(string.format("[ai] Sessão livre reiniciada (%d/%d turnos)", max_t, max_t), vim.log.levels.INFO)
      end
    end
    local turn = {
      prompt = clean,
      reply = "",
      tools = {},
      tool_index = {},
      done = false,
      err = nil,
    }
    table.insert(st.turns, turn)
    ensure_window(root)

    local extra = context.inline_refs(clean, root)
    local payload = extra and (clean .. "\n\n" .. extra) or clean
    acp.send(payload, {
      on_tool = function(info)
        local idx = info.id and turn.tool_index[info.id]
        if idx then
          local cur = turn.tools[idx]
          cur.title = info.title or cur.title
          cur.status = info.status or cur.status
        else
          table.insert(turn.tools, {
            id = info.id,
            title = info.title,
            kind = info.kind,
            status = info.status or "in_progress",
          })
          if info.id then
            turn.tool_index[info.id] = #turn.tools
          end
        end
        render(root)
      end,
      on_chunk = function(delta)
        turn.reply = turn.reply .. delta
        render(root)
      end,
      on_done = function(err)
        turn.done = true
        turn.err = err
        local cur_info = acp.session_info(root, CHAT_KEY)
        st.sid = cur_info and cur_info.sid or st.sid
        render(root)
      end,
    }, { root = root, file = CHAT_KEY, prompt_key = "free-chat", fresh = reset_now })
  end

  if initial_text and vim.trim(initial_text) ~= "" then
    submit(initial_text)
    return
  end

  palette.open({
    ref = vim.fs.basename(root),
    root = root,
    title_tag = "pesquisa livre",
    allow_skills = false,
    on_submit = submit,
  })
end

--- Abre a janela de sessão livre (e abre o prompt se ainda estiver vazia).
---@param root? string
function M.open(root)
  root = acp.root(root)
  local st = get_state(root)
  ensure_window(root)
  if #st.turns == 0 then
    M.ask(root)
  end
end

--- Reinicia o histórico e cria uma nova sessão ACP livre.
---@param root? string
function M.reset(root)
  root = acp.root(root)
  local st = get_state(root)
  st.turns = {}
  st.sid = nil
  render(root)
  acp.new_session(root, nil, CHAT_KEY)
end

return M
