local providers = require("config.module-ai.providers")

local M = {}

local ns = vim.api.nvim_create_namespace("module_ai_hud")
local frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local cards = {}
local pill = { win = nil, buf = nil }

local function setup_hl()
  local hl = vim.api.nvim_set_hl
  if vim.o.background == "light" then
    hl(0, "AiHudBorder", { fg = "#cb9000", bg = "#ececec" })
    hl(0, "AiHudTitle", { fg = "#325cc0", bg = "#e0e0e0" })
    hl(0, "AiHudMeta", { fg = "#777777", bg = "#ececec" })
    hl(0, "AiHudText", { fg = "#000000", bg = "#ececec" })
    hl(0, "AiHudTool", { fg = "#7a3e9d", bg = "#ececec" })
    hl(0, "AiHudDone", { fg = "#448c27", bg = "#ececec" })
    hl(0, "AiHudError", { fg = "#aa3731", bg = "#ececec" })
  else
    hl(0, "AiHudBorder", { fg = "#cd974b", bg = "#162022" })
    hl(0, "AiHudTitle", { fg = "#dfdf8e", bg = "#182325" })
    hl(0, "AiHudMeta", { fg = "#7d7d7d", bg = "#162022" })
    hl(0, "AiHudText", { fg = "#cecece", bg = "#162022" })
    hl(0, "AiHudTool", { fg = "#cc8bc9", bg = "#162022" })
    hl(0, "AiHudDone", { fg = "#95cb82", bg = "#162022" })
    hl(0, "AiHudError", { fg = "#d13e23", bg = "#162022" })
  end
end

setup_hl()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("ModuleAiHudHighlights", { clear = true }),
  callback = setup_hl,
})

local function close_pill()
  if pill.win and vim.api.nvim_win_is_valid(pill.win) then
    vim.api.nvim_win_close(pill.win, true)
  end
  pill.win = nil
end

local function update_pill(card)
  if card.done or vim.api.nvim_get_current_buf() == card.buf then
    close_pill()
    return
  end
  if not (pill.buf and vim.api.nvim_buf_is_valid(pill.buf)) then
    pill.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[pill.buf].bufhidden = "hide"
  end
  local text = string.format(" ◈ %s %s %s ", card.provider_label, frames[card.spin_i], card.label)
  vim.api.nvim_buf_set_lines(pill.buf, 0, -1, false, { text })
  local w = vim.fn.strdisplaywidth(text)
  local cfg = {
    relative = "editor",
    row = math.max(0, vim.o.lines - 3),
    col = math.max(0, vim.o.columns - w - 3),
    width = math.max(1, w),
    height = 1,
    style = "minimal",
    border = "rounded",
    focusable = false,
  }
  if pill.win and vim.api.nvim_win_is_valid(pill.win) then
    vim.api.nvim_win_set_config(pill.win, cfg)
  else
    pill.win = vim.api.nvim_open_win(pill.buf, false, cfg)
  end
end

local function elapsed_str(card)
  local ns_diff = (card.end_ns or vim.uv.hrtime()) - card.start_ns
  return string.format("%.1fs", ns_diff / 1e9)
end

local function tool_icon(status)
  if status == "completed" then
    return "✓"
  elseif status == "failed" or status == "error" then
    return "✕"
  end
  return "◌"
end

local function render_vlines(card)
  local secs = elapsed_str(card)
  if card.done and card.err then
    local msg = tostring(card.err.message or card.err):gsub("%s+", " ")
    return {
      {
        { "╰─ ◈ ERR · " .. card.label .. " (" .. secs .. ") · ", "AiHudError" },
        { msg:sub(1, 60), "AiHudText" },
        { "  [SPC a x fecha · SPC a o detalhes]", "AiHudMeta" },
      },
    }
  end

  if card.done then
    return {
      {
        { string.format("╰─ ◈ DONE · %s (%s · %d tools)", card.label, secs, #card.tools), "AiHudDone" },
        { "  [SPC a x fecha · SPC a o detalhes]", "AiHudMeta" },
      },
    }
  end

  local vlines = {}
  table.insert(vlines, {
    { "╭─ ", "AiHudBorder" },
    { "◈ " .. card.provider_label .. " · " .. card.label .. " ", "AiHudTitle" },
    { string.format("· %s %s (%s) ", card.status:upper(), frames[card.spin_i], secs), "AiHudMeta" },
    { "─╮", "AiHudBorder" },
  })

  local max_w = math.min(92, math.max(48, vim.o.columns - 12))
  local start_idx = math.max(1, #card.tools - 4)
  for i = start_idx, #card.tools do
    local t = card.tools[i]
    table.insert(vlines, {
      { "│ ", "AiHudBorder" },
      { "▸ " .. tool_icon(t.status) .. " ", "AiHudTool" },
      { (t.title or t.kind or "tool"):sub(1, max_w), "AiHudText" },
    })
  end

  if #card.tools == 0 then
    table.insert(vlines, {
      { "│ ", "AiHudBorder" },
      { "aguardando resposta...", "AiHudMeta" },
    })
  end

  table.insert(vlines, {
    { "╰─ ", "AiHudBorder" },
    { "[SPC a x cancela/fecha · SPC a o expande] ─╯", "AiHudMeta" },
  })
  return vlines
end

local function draw(card)
  if not vim.api.nvim_buf_is_valid(card.buf) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(card.buf)
  local pos = card.id and vim.api.nvim_buf_get_extmark_by_id(card.buf, ns, card.id, {})
  local row = (pos and pos[1]) or math.max(0, math.min(card.line_0, line_count - 1))
  local opts = { virt_lines = render_vlines(card), virt_lines_above = false }
  if card.id then
    opts.id = card.id
  end
  card.id = vim.api.nvim_buf_set_extmark(card.buf, ns, row, 0, opts)
  cards[card.buf][card.id] = card
end

local function stop_timer(card)
  if card.timer then
    card.timer:stop()
    card.timer:close()
    card.timer = nil
  end
end

local function ensure_buf(buf)
  if cards[buf] then
    return
  end
  cards[buf] = {}
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      for _, c in pairs(cards[buf] or {}) do
        stop_timer(c)
      end
      cards[buf] = nil
    end,
  })
end

local expand_lines = {}
local expanded_win = nil
local expanded_buf = nil
local last_panel_card = nil

local function populate_expand(b)
  if not (b and vim.api.nvim_buf_is_valid(b)) then
    return
  end
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, expand_lines)
  vim.bo[b].modifiable = false
end

local function toggle_expand_win()
  return require("config.ui.split_t")("buffer", populate_expand, "right", "markdown")
end

local function format_panel_lines(card)
  local spin = card.done and "✓" or frames[card.spin_i]
  local state_tag = card.done and "DONE" or card.status:upper()
  local lines = {
    "",
    string.format("# ◈ %s · %s · %s %s (%s)", card.provider_label, card.label, state_tag, spin, elapsed_str(card)),
    "",
  }
  if #card.tools > 0 then
    table.insert(lines, "## Ferramentas")
    for _, t in ipairs(card.tools) do
      table.insert(lines, string.format("- `%s` %s", tool_icon(t.status), t.title or t.kind or "tool"))
    end
    table.insert(lines, "")
  end
  if card.err then
    table.insert(lines, "## Erro")
    table.insert(lines, tostring(card.err.message or card.err))
    table.insert(lines, "")
  end
  if card.text ~= "" then
    table.insert(lines, "## Resposta")
    vim.list_extend(lines, vim.split(card.text, "\n", { plain = true }))
  elseif not card.done then
    table.insert(lines, "_Aguardando resposta..._")
  end
  return lines
end

local function render_panel(card)
  expand_lines = format_panel_lines(card)
  populate_expand(expanded_buf)
end

local function new_card(opts, on_render)
  local card = {
    buf = opts.buf,
    line_0 = opts.line_0,
    label = opts.label or providers.current().label,
    provider_label = providers.current().label,
    start_ns = vim.uv.hrtime(),
    end_ns = nil,
    spin_i = 1,
    status = "thinking",
    tools = {},
    tool_index = {},
    text = "",
    done = false,
    err = nil,
    id = nil,
    timer = vim.uv.new_timer(),
  }

  function card:push_tool(info)
    local idx = info.id and self.tool_index[info.id]
    if idx then
      local cur = self.tools[idx]
      cur.title = info.title or cur.title
      cur.kind = info.kind or cur.kind
      cur.status = info.status or cur.status
    else
      table.insert(self.tools, {
        id = info.id,
        title = info.title,
        kind = info.kind,
        status = info.status or "in_progress",
      })
      if info.id then
        self.tool_index[info.id] = #self.tools
      end
    end
    self.status = "running"
    on_render(self)
  end

  function card:push_chunk(delta)
    self.text = self.text .. delta
    self.status = "streaming"
    on_render(self)
  end

  function card:set_status(msg)
    self.status = msg
    on_render(self)
  end

  function card:finish(err_obj)
    if self.done then
      return
    end
    self.done = true
    self.err = err_obj
    self.end_ns = vim.uv.hrtime()
    stop_timer(self)
    close_pill()
    on_render(self)
  end

  function card:dismiss()
    self.done = true
    stop_timer(self)
    close_pill()
    if self.buf and vim.api.nvim_buf_is_valid(self.buf) and self.id then
      pcall(vim.api.nvim_buf_del_extmark, self.buf, ns, self.id)
      if cards[self.buf] then
        cards[self.buf][self.id] = nil
      end
    end
  end

  return card
end

--- Inicia um card HUD em `virt_lines` ancorado abaixo de `line_0`.
---@param buf integer
---@param line_0 integer
---@param opts? { label?: string }
---@return table
function M.start(buf, line_0, opts)
  opts = opts or {}
  ensure_buf(buf)
  local card = new_card({
    buf = buf,
    line_0 = line_0,
    label = opts.label,
  }, draw)

  draw(card)
  card.timer:start(0, 100, vim.schedule_wrap(function()
    if card.done or not vim.api.nvim_buf_is_valid(card.buf) then
      stop_timer(card)
      close_pill()
      return
    end
    card.spin_i = (card.spin_i % #frames) + 1
    draw(card)
    update_pill(card)
  end))

  return card
end

--- Inicia uma resposta streaming direto no buffer flutuante (`split_t.lua`), sem sujar o arquivo.
---@param opts? { label?: string }
---@return table
function M.start_buffer(opts)
  opts = opts or {}
  if last_panel_card and not last_panel_card.done then
    stop_timer(last_panel_card)
  end

  local card = new_card({
    label = opts.label,
  }, render_panel)
  last_panel_card = card
  expand_lines = format_panel_lines(card)

  if expanded_win and vim.api.nvim_win_is_valid(expanded_win) then
    vim.api.nvim_set_current_win(expanded_win)
    populate_expand(expanded_buf)
  else
    expanded_win, expanded_buf = toggle_expand_win()
    populate_expand(expanded_buf)
  end

  card.timer:start(0, 100, vim.schedule_wrap(function()
    if card.done or not (expanded_buf and vim.api.nvim_buf_is_valid(expanded_buf)) then
      stop_timer(card)
      return
    end
    card.spin_i = (card.spin_i % #frames) + 1
    render_panel(card)
  end))

  return card
end

local function find_card(buf, line_0)
  local buf_cards = cards[buf]
  if not buf_cards or next(buf_cards) == nil then
    return nil, nil
  end
  local best_id, best_card, best_dist, best_ns
  for id, card in pairs(buf_cards) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, ns, id, {})
    local row = (pos and pos[1]) or card.line_0 or 0
    local dist = math.abs(row - line_0)
    if not best_card or dist < best_dist or (dist == best_dist and card.start_ns > best_ns) then
      best_id, best_card, best_dist, best_ns = id, card, dist, card.start_ns
    end
  end
  return best_id, best_card
end

--- Fecha o card mais próximo (ou o painel focado) e cancela turno ativo se houver.
---@param on_cancel? fun()
function M.clear(on_cancel)
  if last_panel_card and not last_panel_card.done and on_cancel then
    on_cancel()
    stop_timer(last_panel_card)
  end
  if expanded_win and vim.api.nvim_win_is_valid(expanded_win)
    and vim.api.nvim_get_current_win() == expanded_win
  then
    toggle_expand_win()
    expanded_win = nil
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local buf_cards = cards[buf]
  if not buf_cards or next(buf_cards) == nil then
    if on_cancel then
      on_cancel()
    end
    return
  end
  local id, card = find_card(buf, line_0)
  if id and card then
    if not card.done and on_cancel then
      on_cancel()
    end
    stop_timer(card)
    close_pill()
    vim.api.nvim_buf_del_extmark(buf, ns, id)
    buf_cards[id] = nil
  end
end

--- Limpa todos os cards HUD de todos os buffers.
function M.clear_all()
  close_pill()
  if last_panel_card then
    stop_timer(last_panel_card)
  end
  if expanded_win and vim.api.nvim_win_is_valid(expanded_win) then
    toggle_expand_win()
    expanded_win = nil
  end
  for buf, buf_cards in pairs(cards) do
    for _, c in pairs(buf_cards) do
      stop_timer(c)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    end
  end
  cards = {}
end

--- Expande o card mais próximo (ou última resposta do painel) em `split_t.lua` (toggle).
function M.expand()
  if expanded_win and vim.api.nvim_win_is_valid(expanded_win) then
    local w, b = toggle_expand_win()
    expanded_win = nil
    return w, b
  end

  local buf = vim.api.nvim_get_current_buf()
  local line_0 = vim.api.nvim_win_get_cursor(0)[1] - 1
  local _, card = find_card(buf, line_0)
  card = card or last_panel_card
  if not card then
    vim.notify("[ai] Nenhum card HUD para expandir", vim.log.levels.WARN)
    return
  end

  expand_lines = format_panel_lines(card)
  local w, b = toggle_expand_win()
  populate_expand(b)
  expanded_win = w
  expanded_buf = b
  return w, b
end

return M
