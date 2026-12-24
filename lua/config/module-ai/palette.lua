local prompts = require("config.module-ai.prompts")
local providers = require("config.module-ai.providers")

local M = {}
M.history = {}

local function open_picker(on_pick)
  local items = prompts.list_skills()
  if #items == 0 then
    vim.notify("[ai] Nenhuma skill encontrada em prompts/skill/", vim.log.levels.WARN)
    return
  end
  vim.ui.select(items, {
    prompt = "Selecionar skill (.md):",
    format_item = function(item)
      return item.name
    end,
  }, function(choice)
    if choice then
      on_pick(choice.name)
    end
  end)
end

local function bottom_viewport_row(height)
  local status = (vim.o.laststatus >= 2 or (vim.o.laststatus == 1 and #vim.api.nvim_tabpage_list_wins(0) > 1)) and 1 or 0
  return math.max(0, vim.o.lines - vim.o.cmdheight - status - height - 2)
end

--- Abre a Command Palette flutuante na parte inferior do viewport para comando ou skill `.md`.
---@param opts? { ref?: string, title_tag?: string, allow_skills?: boolean, on_submit?: fun(text: string, skill_name?: string) }
---@return integer win, integer buf, fun() close
function M.open(opts)
  opts = opts or {}
  local allow_skills = opts.allow_skills ~= false
  local origin_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"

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
    and " ⏎ enviar · C-j nova linha · Tab skill · ↑↓ histórico · Esc sair "
    or " ⏎ buscar · C-j nova linha · ↑↓ histórico · Esc sair "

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

  vim.keymap.set({ "i", "n" }, "<CR>", submit, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<Esc>", close, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<C-c>", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<Up>", function() hist_nav(-1) end, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<Down>", function() hist_nav(1) end, { buffer = buf, nowait = true })
  if allow_skills then
    vim.keymap.set({ "i", "n" }, "<Tab>", function()
      vim.cmd.stopinsert()
      open_picker(function(name)
        selected_skill = name
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_win_set_config(win, { title = title_str() })
          vim.api.nvim_set_current_win(win)
          vim.cmd.startinsert()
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