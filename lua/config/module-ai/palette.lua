local prompts = require("config.module-ai.prompts")
local providers = require("config.module-ai.providers")

local M = {}
M.history = {}

local MAX_COMPLETE_ITEMS = 60
local complete_root = nil

--- `completefunc` da palette: completa `#rule` (prompts/rules) e `#arquivo` (rg --files).
---@param findstart integer
---@param base string
---@return integer|table
function M.complete(findstart, base)
  if findstart == 1 then
    local line = vim.api.nvim_get_current_line():sub(1, vim.api.nvim_win_get_cursor(0)[2])
    local start = line:find("#[%w%._/%-]*$")
    return start and start or -3
  end
  local needle = base:lower()
  local out = {}
  for _, name in ipairs(prompts.list_rules()) do
    if name:lower():find(needle, 1, true) then
      table.insert(out, { word = name, menu = "[rule]" })
    end
  end
  local res = vim.system({ "rg", "--files" }, { cwd = complete_root or vim.fn.getcwd(), text = true }):wait()
  for _, f in ipairs(vim.split(res.stdout or "", "\n", { plain = true, trimempty = true })) do
    if #out >= MAX_COMPLETE_ITEMS then
      break
    end
    if f:lower():find(needle, 1, true) then
      table.insert(out, { word = f, menu = "[file]" })
    end
  end
  return out
end

local function open_picker(actions, on_pick_skill, on_pick_action)
  local items = {}
  for _, act in ipairs(actions or {}) do
    table.insert(items, { kind = "action", name = act.name, label = "[action] " .. act.label, run = act.run })
  end
  for _, sk in ipairs(prompts.list_skills()) do
    table.insert(items, { kind = "skill", name = sk.name, label = "[skill] " .. sk.name })
  end
  if #items == 0 then
    vim.notify("[ai] Nenhuma ação ou skill encontrada", vim.log.levels.WARN)
    return
  end
  vim.ui.select(items, {
    prompt = "Selecionar ação / skill:",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    if choice.kind == "action" then
      on_pick_action(choice)
    else
      on_pick_skill(choice.name)
    end
  end)
end

local function bottom_viewport_row(height)
  local status = (vim.o.laststatus >= 2 or (vim.o.laststatus == 1 and #vim.api.nvim_tabpage_list_wins(0) > 1)) and 1 or 0
  return math.max(0, vim.o.lines - vim.o.cmdheight - status - height - 2)
end

--- Abre a Command Palette flutuante na parte inferior do viewport para comando, ação ou skill `.md`.
---@param opts? { ref?: string, root?: string, title_tag?: string, allow_skills?: boolean, actions?: { name: string, label: string, run: fun() }[], on_submit?: fun(text: string, skill_name?: string) }
---@return integer win, integer buf, fun() close
function M.open(opts)
  opts = opts or {}
  complete_root = opts.root or vim.fs.root(0, ".git") or vim.fn.getcwd()
  local allow_skills = opts.allow_skills ~= false
  local origin_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].completefunc = "v:lua.require'config.module-ai.palette'.complete"

  local selected_skill = nil
  local function title_str()
    local prov = providers.current()
    local base = " ◈ " .. (prov and prov.label or "AI") .. " · " .. (opts.ref or "comando")
    local tag = selected_skill or opts.title_tag
    if tag then
      base = base .. " · [" .. tag .. "]"
    end
    return base .. " "
  end

  local footer = allow_skills
    and " ⏎ enviar · # rule/arquivo · C-j nova linha · Tab ação/skill · ↑↓ histórico · Esc sair "
    or " ⏎ enviar · # rule/arquivo · C-j nova linha · ↑↓ histórico · Esc sair "

  local width = math.max(58, math.floor(vim.o.columns * 0.55))
  local height = 2
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = bottom_viewport_row(height),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = title_str(),
    title_pos = "left",
    footer = footer,
    footer_pos = "center",
  })
  vim.wo[win].wrap = true

  local last_line = vim.api.nvim_buf_line_count(buf)
  local last_col = #(vim.api.nvim_buf_get_lines(buf, last_line - 1, last_line, false)[1] or "")
  vim.api.nvim_win_set_cursor(win, { last_line, last_col })

  local hist_i = #M.history + 1

  local function close()
    vim.cmd.stopinsert()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_win_is_valid(origin_win) then
      vim.api.nvim_set_current_win(origin_win)
    end
  end

  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    close()
    if text ~= "" or selected_skill then
      if text ~= "" then
        table.insert(M.history, text)
      end
      if opts.on_submit then
        opts.on_submit(text, selected_skill)
      end
    end
  end

  local function hist_nav(delta)
    local n = #M.history
    local next_i = math.max(1, math.min(hist_i + delta, n + 1))
    if next_i == hist_i then
      return
    end
    hist_i = next_i
    local lines = hist_i <= n and vim.split(M.history[hist_i], "\n", { plain = true }) or { "" }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(win, { #lines, #lines[#lines] })
  end

  local function pum_or(key, fn)
    return function()
      if vim.fn.pumvisible() == 1 then
        return key
      end
      vim.schedule(fn)
      return ""
    end
  end

  vim.keymap.set("i", "<CR>", pum_or("<C-y>", submit), { buffer = buf, nowait = true, expr = true })
  vim.keymap.set("i", "<Esc>", pum_or("<C-e>", close), { buffer = buf, nowait = true, expr = true })
  vim.keymap.set("i", "<Up>", pum_or("<C-p>", function() hist_nav(-1) end), { buffer = buf, nowait = true, expr = true })
  vim.keymap.set("i", "<Down>", pum_or("<C-n>", function() hist_nav(1) end), { buffer = buf, nowait = true, expr = true })
  vim.keymap.set("i", "#", "#<C-x><C-u>", { buffer = buf, nowait = true })
  vim.keymap.set("n", "<CR>", submit, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<C-c>", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Up>", function() hist_nav(-1) end, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Down>", function() hist_nav(1) end, { buffer = buf, nowait = true })
  if allow_skills then
    vim.keymap.set({ "i", "n" }, "<Tab>", function()
      vim.cmd.stopinsert()
      open_picker(opts.actions, function(name)
        selected_skill = name
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_win_set_config(win, { title = title_str() })
          vim.api.nvim_set_current_win(win)
          vim.cmd.startinsert()
        end
      end, function(act)
        close()
        if act.run then
          act.run()
        end
      end)
    end, { buffer = buf, nowait = true })
  end
  vim.keymap.set("i", "<C-j>", function()
    local pos = vim.api.nvim_win_get_cursor(win)
    local r, c = pos[1] - 1, pos[2]
    vim.api.nvim_buf_set_text(buf, r, c, r, c, { "", "" })
    vim.api.nvim_win_set_cursor(win, { pos[1] + 1, 0 })
  end, { buffer = buf, nowait = true })

  vim.cmd("startinsert!")
  return win, buf, close
end

return M