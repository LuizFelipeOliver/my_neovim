local providers = require("config.module-ai.providers")

local M = {}

---@class AcpCallbacks
---@field on_chunk? fun(delta: string)
---@field on_thought? fun()
---@field on_tool? fun(info: { id?: string, title?: string, kind?: string, status?: string })
---@field on_done? fun(err?: table, res?: table)

local MAX_FILE_TURNS = 6
local workers = {}

local function redraw_status()
  vim.schedule(function()
    vim.cmd("redrawstatus")
  end)
end

--- Normaliza o diretório raiz do projeto.
---@param dir? string
---@return string
function M.root(dir)
  local raw = dir or vim.fs.root(0, ".git") or vim.fn.getcwd()
  local norm = vim.fs.normalize(raw):gsub("/+$", "")
  return norm ~= "" and norm or "/"
end

local function worker_key(root, prov)
  return (prov or providers.current()).name .. "\0" .. root
end

local function send_rpc(w, obj)
  if not w.job then
    return
  end
  vim.api.nvim_chan_send(w.job, vim.json.encode(obj) .. "\n")
end

local function request(w, method, params, cb)
  local id = w.next_id
  w.next_id = id + 1
  w.pending[id] = cb
  send_rpc(w, { jsonrpc = "2.0", id = id, method = method, params = params })
end

local function fail_all(w, msg)
  local err = { message = msg }
  if w.active and w.active.callbacks and w.active.callbacks.on_done then
    local cb = w.active.callbacks.on_done
    vim.schedule(function()
      cb(err)
    end)
  end
  w.active = nil
  redraw_status()
  local queue = w.queue
  w.queue = {}
  for _, item in ipairs(queue) do
    if item.callbacks and item.callbacks.on_done then
      local cb = item.callbacks.on_done
      vim.schedule(function()
        cb(err)
      end)
    end
  end
end

local function stop_worker(key)
  local w = workers[key]
  if not w then
    return
  end
  w.stopping = true
  workers[key] = nil
  redraw_status()
  if w.job then
    pcall(vim.fn.jobstop, w.job)
    w.job = nil
  end
end

local function pick_permission_option(options)
  for _, opt in ipairs(options) do
    if opt.kind == "allow_always" or opt.kind == "allow_once" then
      return opt
    end
  end
  return options[1]
end

local function handle_update(w, update)
  local cb = w.active and w.active.callbacks
  if not cb then
    return
  end
  local kind = update.sessionUpdate
  if kind == "agent_message_chunk" and update.content and type(update.content.text) == "string" then
    if cb.on_chunk then
      local text = update.content.text
      vim.schedule(function()
        cb.on_chunk(text)
      end)
    end
  elseif kind == "agent_thought_chunk" then
    if cb.on_thought then
      vim.schedule(cb.on_thought)
    end
  elseif kind == "tool_call" or kind == "tool_call_update" then
    if cb.on_tool then
      local info = {
        id = update.toolCallId,
        title = update.title,
        kind = update.kind,
        status = update.status,
      }
      vim.schedule(function()
        cb.on_tool(info)
      end)
    end
  end
end

local function handle_message(w, msg)
  if msg.id ~= nil and msg.method then
    if msg.method == "session/request_permission" and msg.params and type(msg.params.options) == "table" then
      local chosen = pick_permission_option(msg.params.options)
      if chosen and chosen.optionId then
        send_rpc(w, {
          jsonrpc = "2.0",
          id = msg.id,
          result = { outcome = { outcome = "selected", optionId = chosen.optionId } },
        })
        return
      end
    end
    send_rpc(w, {
      jsonrpc = "2.0",
      id = msg.id,
      error = { code = -32601, message = "Unsupported client request: " .. tostring(msg.method) },
    })
  elseif msg.id ~= nil then
    local cb = w.pending[msg.id]
    w.pending[msg.id] = nil
    if cb then
      cb(msg.error, msg.result)
    end
  elseif msg.method == "session/update" and msg.params and msg.params.update then
    handle_update(w, msg.params.update)
  end
end

local function create_session(w, cb)
  request(w, "session/new", { cwd = w.root, mcpServers = {} }, function(sess_err, res)
    if sess_err or not (res and res.sessionId) then
      if cb then
        cb(sess_err or { message = "ACP session/new failed" })
      end
      return
    end
    w.sid = res.sessionId
    w.session_turns = 0
    local function finish()
      w.ready = true
      redraw_status()
      if cb then
        cb(nil, res)
      end
    end
    if w.provider.session_mode then
      request(w, "session/set_mode", { sessionId = w.sid, modeId = w.provider.session_mode }, function()
        finish()
      end)
    else
      finish()
    end
  end)
end

local function pump(key)
  local w = workers[key]
  if not w or not w.ready or w.active or #w.queue == 0 then
    return
  end

  local next_item = w.queue[1]
  local need_fresh = next_item.fresh
    or (next_item.file ~= nil and ((w.session_file ~= nil and w.session_file ~= next_item.file) or w.session_turns >= MAX_FILE_TURNS))

  if need_fresh then
    w.ready = false
    create_session(w, function(err)
      if err then
        fail_all(w, err.message or "ACP session/new failed")
        stop_worker(key)
        return
      end
      w.session_file = next_item.file
      next_item.fresh = false
      pump(key)
    end)
    return
  end

  local item = table.remove(w.queue, 1)
  if item.file and not w.session_file then
    w.session_file = item.file
  end
  w.active = item
  redraw_status()
  request(w, "session/prompt", {
    sessionId = w.sid,
    prompt = { { type = "text", text = item.text } },
  }, function(err, res)
    w.active = nil
    w.session_turns = w.session_turns + 1
    redraw_status()
    if item.callbacks and item.callbacks.on_done then
      vim.schedule(function()
        item.callbacks.on_done(err, res)
      end)
    end
    pump(key)
  end)
end

local function ensure_worker(root, prov)
  local key = worker_key(root, prov)
  local existing = workers[key]
  if existing and existing.job then
    return existing, key
  end
  local w = {
    key = key,
    root = root,
    provider = prov,
    job = nil,
    sid = nil,
    session_file = nil,
    session_turns = 0,
    next_id = 1,
    pending = {},
    active = nil,
    buf = "",
    ready = false,
    queue = {},
    stopping = false,
  }
  workers[key] = w

  local job = vim.fn.jobstart(prov.cmd(), {
    cwd = root,
    on_stdout = function(_, data)
      if not data then
        return
      end
      w.buf = w.buf .. data[1]
      for i = 2, #data do
        local line = vim.trim(w.buf)
        if line ~= "" then
          local ok, msg = pcall(vim.json.decode, line)
          if ok and type(msg) == "table" then
            handle_message(w, msg)
          end
        end
        w.buf = data[i]
      end
    end,
    on_exit = function(_, code)
      workers[key] = nil
      w.job = nil
      if not w.stopping then
        fail_all(w, prov.name .. " acp exited (" .. tostring(code) .. ")")
      end
    end,
  })

  if job <= 0 then
    workers[key] = nil
    return nil, key
  end
  w.job = job

  request(w, "initialize", {
    protocolVersion = 1,
    clientCapabilities = vim.empty_dict(),
    clientInfo = { name = "nvim-module-ai", version = "0.1" },
  }, function(init_err)
    if init_err then
      fail_all(w, init_err.message or "ACP initialize failed")
      stop_worker(key)
      return
    end
    create_session(w, function(sess_err)
      if sess_err then
        fail_all(w, sess_err.message or "ACP session/new failed")
        stop_worker(key)
        return
      end
      pump(key)
    end)
  end)

  return w, key
end

--- Envia um prompt para a sessão ACP do provider ativo (inicia o worker sob demanda).
---@param text string
---@param callbacks? AcpCallbacks
---@param opts? { root?: string, file?: string, fresh?: boolean }
function M.send(text, callbacks, opts)
  opts = opts or {}
  local root = M.root(opts.root)
  local prov = providers.current()
  local w, key = ensure_worker(root, prov)
  if not w then
    if callbacks and callbacks.on_done then
      vim.schedule(function()
        callbacks.on_done({ message = "Falha ao iniciar " .. prov.name .. " acp" })
      end)
    end
    return
  end
  table.insert(w.queue, {
    text = text,
    callbacks = callbacks or {},
    file = opts.file,
    fresh = opts.fresh or false,
  })
  pump(key)
end

--- Cria uma nova sessão ACP no worker do provider ativo sem reiniciar o processo.
---@param root? string
---@param cb? fun(err?: table)
function M.new_session(root, cb)
  local key = worker_key(M.root(root))
  local w = workers[key]
  if not w or not w.job then
    if cb then
      cb(nil)
    end
    return
  end
  w.ready = false
  w.session_file = nil
  w.session_turns = 0
  create_session(w, function(err)
    if not err and not cb then
      vim.schedule(function()
        vim.notify("[ai] Nova sessão ACP (" .. w.provider.name .. ")")
      end)
    end
    if cb then
      cb(err)
    end
    if not err then
      pump(key)
    end
  end)
end

--- Retorna informações atuais da sessão ACP do provider ativo no workspace.
---@param root? string
---@return { provider: string, sid?: string, file?: string, turns: integer, max_turns: integer, busy: boolean, job?: integer }?
function M.session_info(root)
  local w = workers[worker_key(M.root(root))]
  if not w then
    return nil
  end
  return {
    provider = w.provider.name,
    sid = w.sid,
    file = w.session_file,
    turns = w.session_turns,
    max_turns = MAX_FILE_TURNS,
    busy = (w.active ~= nil) or (#w.queue > 0),
    job = w.job,
  }
end

--- Cancela o turno ativo na sessão ACP do provider ativo.
---@param root? string
function M.cancel(root)
  local w = workers[worker_key(M.root(root))]
  if not w or not w.ready or not w.sid or not w.active then
    return
  end
  send_rpc(w, {
    jsonrpc = "2.0",
    method = "session/cancel",
    params = { sessionId = w.sid },
  })
end

--- Encerra o worker ACP do provider ativo no workspace informado.
---@param root? string
function M.stop(root)
  stop_worker(worker_key(M.root(root)))
end

--- Encerra todos os workers ACP ativos.
function M.stop_all()
  for key in pairs(vim.deepcopy(workers)) do
    stop_worker(key)
  end
end

return M