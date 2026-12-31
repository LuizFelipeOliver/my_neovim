local acp = require("config.module-ai.acp")
local providers = require("config.module-ai.providers")
local context = require("config.module-ai.context")
local inline_card = require("config.ui.inline_card")
local file_nav = require("config.ui.file_nav")

local M = {}

local CHAT_KEY = "__chat__"
local BAR = "▎"
local INPUT_HEIGHT = 3
local FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local ns = vim.api.nvim_create_namespace("module_ai_chat")
local sessions = {}

local function split_lines(s)
  return vim.split((tostring(s or ""):gsub("\r\n", "\n"):gsub("\r", "\n")), "\n", { plain = true })
end

local function one_line(s)
  return (tostring(s or ""):gsub("[\r\n]+", " "))
end

local function elapsed_str(turn)
  if not turn.start_ns then
    return ""
  end
  local diff = (turn.end_ns or vim.uv.hrtime()) - turn.start_ns
  return string.format("%.1fs", diff / 1e9)
end

local function get_state(root)
  if not sessions[root] then
    sessions[root] = {
      turns = {},
      sid = nil,
      buf = nil,
      win = nil,
      input_buf = nil,
      input_win = nil,
      origin_win = nil,
      timer = nil,
      spin_i = 1,
    }
  end
  return sessions[root]
end

local function stop_timer(st)
  if st.timer then
    st.timer:stop()
    st.timer:close()
    st.timer = nil
  end
end

local function has_active_turn(st)
  for _, t in ipairs(st.turns) do
    if not t.done then
      return true
    end
  end
  return false
end

local function is_open(st)
  return (st.win and vim.api.nvim_win_is_valid(st.win))
    or (st.input_win and vim.api.nvim_win_is_valid(st.input_win))
end

local function float_layouts(root)
  local status = vim.o.laststatus > 0 and 1 or 0
  local cols = math.max(1, vim.o.columns)
  local lines = math.max(1, vim.o.lines - vim.o.cmdheight - status)

  local w = math.min(math.max(1, cols - 2), math.max(44, math.floor(cols * 0.45)))
  local total_h = math.min(math.max(8, lines - 2), math.max(14, math.floor((lines - 2) * 0.92)))
  local input_h = INPUT_HEIGHT
  local hist_h = math.max(4, total_h - input_h - 2)
  local col = math.max(0, cols - w - 2)

  local st = get_state(root)
  local prov = providers.current()
  local info = acp.session_info(root, CHAT_KEY)
  local max_t = (info and info.max_turns) or 6
  local counter = #st.turns > 0 and string.format(" [%d/%d]", #st.turns, max_t) or ""
  local title = string.format(" ◈ %s · chat (%s)%s ", prov and prov.label or "AI", vim.fs.basename(root), counter)

  local hist_cfg = {
    relative = "editor",
    width = w,
    height = hist_h,
    row = 0,
    col = col,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "left",
    footer = " Tab input · R nova sessão · q voltar ",
    footer_pos = "right",
  }

  local input_cfg = {
    relative = "editor",
    width = w,
    height = input_h,
    row = hist_h + 2,
    col = col,
    style = "minimal",
    border = "rounded",
    title = " ❯ mensagem ",
    title_pos = "left",
    footer = " <CR> enviar · <C-j> linha · Tab hist · q sair ",
    footer_pos = "right",
  }

  return hist_cfg, input_cfg
end

local function sync_wins(root)
  local st = get_state(root)
  local hist_cfg, input_cfg = float_layouts(root)
  if st.win and vim.api.nvim_win_is_valid(st.win) then
    vim.api.nvim_win_set_config(st.win, hist_cfg)
  end
  if st.input_win and vim.api.nvim_win_is_valid(st.input_win) then
    vim.api.nvim_win_set_config(st.input_win, input_cfg)
  end
end

local function close_window(root)
  local st = get_state(root)
  stop_timer(st)
  if st.input_win and vim.api.nvim_win_is_valid(st.input_win) then
    vim.api.nvim_win_close(st.input_win, true)
  end
  st.input_win = nil
  if st.win and vim.api.nvim_win_is_valid(st.win) then
    vim.api.nvim_win_close(st.win, true)
  end
  st.win = nil
  pcall(vim.cmd, "stopinsert")
  if st.origin_win and vim.api.nvim_win_is_valid(st.origin_win) then
    pcall(vim.api.nvim_set_current_win, st.origin_win)
  end
end

local function focus_input(root, start_insert)
  local st = get_state(root)
  if st.input_win and vim.api.nvim_win_is_valid(st.input_win) then
    vim.api.nvim_set_current_win(st.input_win)
    if start_insert then
      vim.cmd("startinsert!")
    end
  end
end

local function focus_history(root)
  local st = get_state(root)
  if st.win and vim.api.nvim_win_is_valid(st.win) then
    pcall(vim.cmd, "stopinsert")
    vim.api.nvim_set_current_win(st.win)
  end
end

local function set_header_mark(buf, row_0, chunks, bg_hl)
  local virt = {}
  for _, c in ipairs(chunks) do
    virt[#virt + 1] = c
  end
  if bg_hl then
    virt[#virt + 1] = { "", bg_hl }
  end
  vim.api.nvim_buf_set_extmark(buf, ns, row_0, 0, {
    virt_text = virt,
    virt_text_pos = "overlay",
    hl_eol = true,
    priority = 150,
  })
end

local function render(root)
  local st = get_state(root)
  if not (st.buf and vim.api.nvim_buf_is_valid(st.buf)) then
    return
  end

  local prov = providers.current()
  local prov_label = (prov and prov.label or "AI"):upper()
  local spin = FRAMES[st.spin_i] or FRAMES[1]

  local lines = {}
  local marks = {}

  local function push(line)
    lines[#lines + 1] = line or ""
    return #lines - 1
  end

  local function add_mark(row_0, chunks, bg_hl)
    marks[#marks + 1] = { row = row_0, chunks = chunks, bg_hl = bg_hl }
  end

  push("")
  if #st.turns == 0 then
    local row = push("")
    add_mark(row, {
      { "Digite abaixo e pressione ", "InlineCardMeta" },
      { "<CR>", "InlineCardTitle" },
      { " para começar.", "InlineCardMeta" },
    })
  else
    for i, t in ipairs(st.turns) do
      if i > 1 then
        push("")
      end

      local user_row = push("")
      add_mark(user_row, {
        { BAR .. " ", "InlineCardHeaderAccent" },
        { "VOCÊ", "InlineCardTitle" },
      })
      for _, pl in ipairs(split_lines(t.prompt)) do
        local r = push("  " .. pl)
        add_mark(r, { { BAR, "InlineCardAccent" } })
      end

      push("")

      local ai_row = push("")
      local elapsed = elapsed_str(t)
      local meta_parts = {}
      if elapsed ~= "" then
        meta_parts[#meta_parts + 1] = elapsed
      end
      if #t.tools > 0 then
        meta_parts[#meta_parts + 1] = string.format("%d %s", #t.tools, #t.tools == 1 and "tool" or "tools")
      end
      local meta_str = #meta_parts > 0 and ("  " .. table.concat(meta_parts, " · ")) or ""

      if t.done and t.err then
        add_mark(ai_row, {
          { BAR .. " ", "InlineCardErrorAccent" },
          { " ✕ " .. prov_label .. " ", "InlineCardErrorBadge" },
          { " ERR" .. meta_str, "InlineCardErrorMeta" },
        })
      elseif t.done then
        add_mark(ai_row, {
          { BAR .. " ", "InlineCardDoneAccent" },
          { " ✓ " .. prov_label .. " ", "InlineCardDoneBadge" },
          { meta_str, "InlineCardDoneMeta" },
        })
      else
        add_mark(ai_row, {
          { BAR .. " ", "InlineCardHeaderAccent" },
          { " ◈ " .. prov_label .. " ", "InlineCardBadge" },
          { " " .. spin .. meta_str, "InlineCardStatus" },
        })
      end

      if #t.tools > 0 then
        for _, tl in ipairs(t.tools) do
          local icon, icon_hl = inline_card.status_icon(tl.status)
          local r = push("")
          add_mark(r, {
            { "  " .. icon .. " ", icon_hl },
            { one_line(tl.title or tl.kind or "tool"), "InlineCardMeta" },
          })
        end
        push("")
      end

      if t.err then
        for _, el in ipairs(split_lines(t.err.message or t.err)) do
          push("  " .. el)
        end
      elseif t.reply ~= "" then
        for _, rl in ipairs(split_lines(t.reply)) do
          push("  " .. rl)
        end
      elseif not t.done then
        local r = push("")
        add_mark(r, { { "  ⋯ pensando...", "InlineCardMeta" } })
      end
    end
  end
  push("")

  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
  vim.bo[st.buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    set_header_mark(st.buf, m.row, m.chunks, m.bg_hl)
  end

  if st.win and vim.api.nvim_win_is_valid(st.win) then
    sync_wins(root)
    local last = vim.api.nvim_buf_line_count(st.buf)
    pcall(vim.api.nvim_win_set_cursor, st.win, { last, 0 })
  end
end

local function ensure_timer(root)
  local st = get_state(root)
  if st.timer or not (st.win and vim.api.nvim_win_is_valid(st.win)) or not has_active_turn(st) then
    return
  end
  st.timer = vim.uv.new_timer()
  st.timer:start(120, 120, vim.schedule_wrap(function()
    if not (st.win and vim.api.nvim_win_is_valid(st.win)) or not has_active_turn(st) then
      stop_timer(st)
      return
    end
    st.spin_i = (st.spin_i % #FRAMES) + 1
    render(root)
  end))
end

local function submit_from_input(root)
  local st = get_state(root)
  if not (st.input_buf and vim.api.nvim_buf_is_valid(st.input_buf)) then
    return
  end
  local raw = table.concat(vim.api.nvim_buf_get_lines(st.input_buf, 0, -1, false), "\n")
  local clean = vim.trim(raw)
  if clean == "" then
    return
  end
  vim.api.nvim_buf_set_lines(st.input_buf, 0, -1, false, { "" })
  M.ask(root, clean)
  focus_input(root, true)
end

local function setup_bufs(root, st)
  if not (st.buf and vim.api.nvim_buf_is_valid(st.buf)) then
    st.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[st.buf].filetype = "markdown"
    vim.bo[st.buf].buftype = "nofile"
    vim.bo[st.buf].bufhidden = "hide"
    vim.bo[st.buf].modifiable = false
    pcall(vim.api.nvim_buf_set_name, st.buf, "ai://chat/" .. vim.fs.basename(root))

    local to_input = function() focus_input(root, true) end
    vim.keymap.set("n", "a", to_input, { buffer = st.buf, nowait = true, desc = "AI Chat: digitar" })
    vim.keymap.set("n", "i", to_input, { buffer = st.buf, nowait = true, desc = "AI Chat: digitar" })
    vim.keymap.set("n", "<CR>", to_input, { buffer = st.buf, nowait = true, desc = "AI Chat: digitar" })
    vim.keymap.set("n", "<Tab>", to_input, { buffer = st.buf, nowait = true, desc = "AI Chat: ir para input" })
    vim.keymap.set("n", "R", function() M.reset(root) end, { buffer = st.buf, nowait = true, desc = "AI Chat: nova sessão" })
    vim.keymap.set("n", "q", function() close_window(root) end, { buffer = st.buf, nowait = true, desc = "AI Chat: voltar" })
  end

  if not (st.input_buf and vim.api.nvim_buf_is_valid(st.input_buf)) then
    st.input_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[st.input_buf].filetype = "markdown"
    vim.bo[st.input_buf].buftype = "nofile"
    vim.bo[st.input_buf].bufhidden = "hide"
    pcall(vim.api.nvim_buf_set_name, st.input_buf, "ai://chat-input/" .. vim.fs.basename(root))

    local send = function() submit_from_input(root) end
    vim.keymap.set("n", "<CR>", send, { buffer = st.input_buf, nowait = true, desc = "AI Chat: enviar" })
    vim.keymap.set("i", "<CR>", send, { buffer = st.input_buf, nowait = true, desc = "AI Chat: enviar" })
    vim.keymap.set("i", "<C-j>", "<CR>", { buffer = st.input_buf, desc = "AI Chat: nova linha" })
    vim.keymap.set("n", "<Tab>", function() focus_history(root) end, { buffer = st.input_buf, nowait = true, desc = "AI Chat: ir para histórico" })
    vim.keymap.set("n", "q", function() close_window(root) end, { buffer = st.input_buf, nowait = true, desc = "AI Chat: voltar" })
  end
end

local function open_window(root, start_in_input)
  local st = get_state(root)
  setup_bufs(root, st)
  local hist_cfg, input_cfg = float_layouts(root)

  if not is_open(st) then
    local cur = vim.api.nvim_get_current_win()
    st.origin_win = cur
  end

  if not (st.win and vim.api.nvim_win_is_valid(st.win)) then
    st.win = vim.api.nvim_open_win(st.buf, false, hist_cfg)
    vim.wo[st.win].wrap = true
    vim.wo[st.win].linebreak = true
    vim.wo[st.win].breakindent = true
    vim.wo[st.win].statuscolumn = "  "
    vim.wo[st.win].signcolumn = "no"
    vim.wo[st.win].number = false
    vim.wo[st.win].relativenumber = false
    vim.wo[st.win].cursorline = false

    file_nav.setup_markdown(st.buf, st.win, {
      target_win = st.origin_win,
      on_open = function()
        close_window(root)
      end,
      root = root,
    })
  end

  if not (st.input_win and vim.api.nvim_win_is_valid(st.input_win)) then
    st.input_win = vim.api.nvim_open_win(st.input_buf, true, input_cfg)
    vim.wo[st.input_win].wrap = true
    vim.wo[st.input_win].linebreak = true
    vim.wo[st.input_win].breakindent = true
    vim.wo[st.input_win].statuscolumn = "  "
    vim.wo[st.input_win].signcolumn = "no"
    vim.wo[st.input_win].number = false
    vim.wo[st.input_win].relativenumber = false
    vim.wo[st.input_win].cursorline = false
  end

  render(root)
  ensure_timer(root)
  if start_in_input then
    focus_input(root, true)
  end
end

vim.api.nvim_create_autocmd("VimResized", {
  group = vim.api.nvim_create_augroup("ModuleAiChatResize", { clear = true }),
  callback = function()
    for root, _ in pairs(sessions) do
      sync_wins(root)
    end
  end,
})

--- Envia uma pergunta para a sessão livre de pesquisa.
---@param root? string
---@param initial_text? string
function M.ask(root, initial_text)
  root = acp.root(root)
  local clean = vim.trim(initial_text or "")
  if clean == "" then
    open_window(root, true)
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
    start_ns = vim.uv.hrtime(),
    end_ns = nil,
    done = false,
    err = nil,
  }
  table.insert(st.turns, turn)
  open_window(root, false)

  local extra = context.inline_refs(clean, root)
  local payload = extra and (clean .. "\n\n" .. extra) or clean
  acp.send(payload, {
    on_tool = function(tool_info)
      local idx = tool_info.id and turn.tool_index[tool_info.id]
      if idx then
        local cur = turn.tools[idx]
        cur.title = tool_info.title or cur.title
        cur.status = tool_info.status or cur.status
      else
        table.insert(turn.tools, {
          id = tool_info.id,
          title = tool_info.title,
          kind = tool_info.kind,
          status = tool_info.status or "in_progress",
        })
        if tool_info.id then
          turn.tool_index[tool_info.id] = #turn.tools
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
      turn.end_ns = vim.uv.hrtime()
      local cur_info = acp.session_info(root, CHAT_KEY)
      st.sid = cur_info and cur_info.sid or st.sid
      if not has_active_turn(st) then
        stop_timer(st)
      end
      render(root)
      if not is_open(st) then
        if err then
          vim.notify("[ai] Chat erro: " .. tostring(err.message or err), vim.log.levels.ERROR)
        else
          vim.notify(string.format("[ai] Chat pronto (%s) · <leader>ac para abrir", elapsed_str(turn)), vim.log.levels.INFO)
        end
      end
    end,
  }, { root = root, file = CHAT_KEY, prompt_key = "free-chat", fresh = reset_now })
end

--- Alterna o float de sessão livre (histórico + input acoplado).
---@param root? string
function M.open(root)
  root = acp.root(root)
  local st = get_state(root)
  if is_open(st) then
    close_window(root)
    return
  end
  open_window(root, true)
end

--- Reinicia o histórico e cria uma nova sessão ACP livre.
---@param root? string
function M.reset(root)
  root = acp.root(root)
  local st = get_state(root)
  stop_timer(st)
  st.turns = {}
  st.sid = nil
  render(root)
  acp.new_session(root, nil, CHAT_KEY)
end

return M
