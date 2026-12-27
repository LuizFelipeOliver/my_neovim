local providers = require("config.module-ai.providers")

local M = {}

---@class AcpCallbacks
---@field on_chunk? fun(delta: string)
---@field on_thought? fun()
---@field on_tool? fun(info: { id?: string, title?: string, kind?: string, status?: string })
---@field on_done? fun(err?: table, res?: table)

local MAX_FILE_TURNS = 6
local MAX_SESSION_POOL = 3
local workers = {}
local preferred_models = {}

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
  local p = prov or providers.current()
  return (p and p.name or "none") .. "\0" .. root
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
  local ready_cbs = w.ready_cbs or {}
  w.ready_cbs = {}
  for _, fn in ipairs(ready_cbs) do
    vim.schedule(function()
      fn(err)
    end)
  end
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

local function is_utility_slot(slot_key)
  return vim.startswith(slot_key, "__")
end

local function touch_lru(w, slot_key)
  if is_utility_slot(slot_key) then
    return
  end
  for i = #w.lru, 1, -1 do
    if w.lru[i] == slot_key then
      table.remove(w.lru, i)
    end
  end
  table.insert(w.lru, slot_key)
end

local function close_slot(w, slot_key)
  local slot = w.sessions[slot_key]
  w.sessions[slot_key] = nil
  for i = #w.lru, 1, -1 do
    if w.lru[i] == slot_key then
      table.remove(w.lru, i)
    end
  end
  if slot and slot.sid and w.job then
    request(w, "session/close", { sessionId = slot.sid }, function() end)
  end
end

local function request_set_model(w, sid, model_id, cb)
  if w.provider.model_config_id then
    request(w, "session/set_config_option", {
      sessionId = sid,
      configId = w.provider.model_config_id,
      value = model_id,
    }, cb)
    return
  end
  request(w, "session/set_model", { sessionId = sid, modelId = model_id }, cb)
end

local function resolve_target_model(w, effort)
  local base = preferred_models[w.provider.name] or w.provider.session_model or w.default_model
  if not base or base == "" or not effort or effort == "" then
    return base
  end
  local stem = base:match("^(.+)%-low$")
    or base:match("^(.+)%-medium$")
    or base:match("^(.+)%-high$")
    or base:match("^(.+)%-xhigh$")
  if not stem then
    return base
  end
  local candidate = stem .. "-" .. effort
  if candidate == base or type(w.models) ~= "table" or #w.models == 0 then
    return base
  end
  for _, m in ipairs(w.models) do
    if m.modelId == candidate then
      return candidate
    end
  end
  return base
end

local function create_session_for(w, slot_key, cb, effort)
  slot_key = slot_key or "__default__"
  request(w, "session/new", { cwd = w.root, mcpServers = {} }, function(sess_err, res)
    if sess_err or not (res and res.sessionId) then
      if cb then
        cb(sess_err or { message = "ACP session/new failed" })
      end
      return
    end
    local cur_model = nil
    if type(res.models) == "table" then
      if type(res.models.availableModels) == "table" then
        w.models = res.models.availableModels
      end
      if type(res.models.currentModelId) == "string" then
        cur_model = res.models.currentModelId
        w.default_model = cur_model
      end
    elseif w.provider.model_config_id and type(res.configOptions) == "table" then
      for _, opt in ipairs(res.configOptions) do
        if opt.id == w.provider.model_config_id and type(opt.options) == "table" then
          local models = {}
          for _, item in ipairs(opt.options) do
            if type(item.value) == "string" then
              table.insert(models, { modelId = item.value, name = item.name })
            end
          end
          w.models = models
          if type(opt.currentValue) == "string" then
            cur_model = opt.currentValue
            w.default_model = cur_model
          end
          break
        end
      end
    end
    local slot = {
      key = slot_key,
      sid = res.sessionId,
      turns = 0,
      seen_prompts = {},
      model = cur_model,
    }
    w.sessions[slot_key] = slot
    w.current_slot = slot_key
    touch_lru(w, slot_key)

    local function finish()
      w.ready = true
      redraw_status()
      local cbs = w.ready_cbs
      w.ready_cbs = {}
      for _, fn in ipairs(cbs) do
        vim.schedule(function()
          fn(nil, w)
        end)
      end
      if cb then
        cb(nil, slot)
      end
    end
    local function apply_model()
      local target = resolve_target_model(w, effort)
      if target and target ~= "" and target ~= slot.model then
        request_set_model(w, slot.sid, target, function(m_err)
          if not m_err then
            slot.model = target
          end
          finish()
        end)
      else
        finish()
      end
    end
    if w.provider.session_mode then
      request(w, "session/set_mode", { sessionId = slot.sid, modeId = w.provider.session_mode }, function()
        apply_model()
      end)
    else
      apply_model()
    end
  end)
end

local function pump(key)
  local w = workers[key]
  if not w or not w.ready or w.active or #w.queue == 0 then
    return
  end

  local next_item = w.queue[1]
  local slot_key = next_item.file or "__default__"

  -- Reaproveita sessão inicial ociosa (__default__ com 0 turnos) no primeiro arquivo aberto
  if not w.sessions[slot_key] and slot_key ~= "__default__" and not next_item.fresh then
    local idle_def = w.sessions["__default__"]
    if idle_def and idle_def.turns == 0 then
      idle_def.key = slot_key
      w.sessions[slot_key] = idle_def
      w.sessions["__default__"] = nil
      touch_lru(w, slot_key)
    end
  end

  local slot = w.sessions[slot_key]
  local need_new = (slot == nil) or next_item.fresh or (slot.turns >= MAX_FILE_TURNS)

  if need_new then
    if slot then
      close_slot(w, slot_key)
    elseif not is_utility_slot(slot_key) and #w.lru >= MAX_SESSION_POOL then
      close_slot(w, w.lru[1])
    end
    w.ready = false
    create_session_for(w, slot_key, function(err)
      if err then
        fail_all(w, err.message or "ACP session/new failed")
        stop_worker(key)
        return
      end
      next_item.fresh = false
      pump(key)
    end, next_item.effort)
    return
  end

  local target_model = resolve_target_model(w, next_item.effort)
  if target_model and target_model ~= "" and slot.model ~= target_model then
    w.ready = false
    request_set_model(w, slot.sid, target_model, function(m_err)
      if not m_err then
        slot.model = target_model
      else
        -- Evita loop se o provider rejeitar o modelId
        slot.model = target_model
      end
      w.ready = true
      pump(key)
    end)
    return
  end

  local item = table.remove(w.queue, 1)
  touch_lru(w, slot_key)
  w.current_slot = slot_key
  w.active = item
  w.active_sid = slot.sid
  if item.prompt_key and item.prompt_key ~= "" then
    slot.seen_prompts[item.prompt_key] = true
  end
  redraw_status()
  request(w, "session/prompt", {
    sessionId = slot.sid,
    prompt = { { type = "text", text = item.text } },
  }, function(err, res)
    w.active = nil
    w.active_sid = nil
    slot.turns = slot.turns + 1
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
    sessions = {},
    lru = {},
    current_slot = "__default__",
    active_sid = nil,
    models = {},
    default_model = nil,
    ready_cbs = {},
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
    local first = w.queue[1]
    local init_slot = (first and first.file) or "__default__"
    create_session_for(w, init_slot, function(sess_err)
      if sess_err then
        fail_all(w, sess_err.message or "ACP session/new failed")
        stop_worker(key)
        return
      end
      pump(key)
    end, first and first.effort)
  end)

  return w, key
end

--- Envia um prompt para a sessão ACP do provider ativo (inicia o worker sob demanda).
---@param text string
---@param callbacks? AcpCallbacks
---@param opts? { root?: string, file?: string, fresh?: boolean, prompt_key?: string, effort?: "low"|"medium"|"high"|"xhigh" }
function M.send(text, callbacks, opts)
  opts = opts or {}
  local root = M.root(opts.root)
  local prov = providers.current()
  if not prov then
    vim.notify("[ai] Nenhum provider configurado (:AiSwitch)", vim.log.levels.WARN)
    if callbacks and callbacks.on_done then
      vim.schedule(function()
        callbacks.on_done({ message = "Nenhum provider configurado (:AiSwitch)" })
      end)
    end
    return
  end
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
    prompt_key = opts.prompt_key,
    effort = opts.effort,
  })
  pump(key)
end

--- Cria uma nova sessão ACP para o arquivo/slot informado (sem derrubar os demais slots do pool LRU).
---@param root? string
---@param cb? fun(err?: table)
---@param file? string
function M.new_session(root, cb, file)
  local key = worker_key(M.root(root))
  local w = workers[key]
  if not w or not w.job then
    if cb then
      cb(nil)
    end
    return
  end
  local slot_key = (file and file ~= "") and file or w.current_slot or "__default__"
  close_slot(w, slot_key)
  w.ready = false
  create_session_for(w, slot_key, function(err)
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

--- Retorna o modelo configurado/preferido para o provider atual sem iniciar o worker.
---@param prov_name? string
---@return string?
function M.current_model(prov_name)
  local prov = prov_name and providers.get(prov_name) or providers.current()
  if not prov then
    return nil
  end
  return preferred_models[prov.name] or prov.session_model
end

--- Retorna informações da sessão ACP (do arquivo informado ou do slot atual) no workspace.
---@param root? string
---@param file? string
---@return { provider: string, sid?: string, model?: string, file?: string, turns: integer, max_turns: integer, pool_size: integer, busy: boolean, job?: integer, seen_prompts: table<string, boolean> }?
function M.session_info(root, file)
  local w = workers[worker_key(M.root(root))]
  if not w then
    return nil
  end
  local slot
  if file ~= nil then
    slot = w.sessions[file]
  else
    slot = w.sessions[w.current_slot]
  end
  local cur_model = (slot and slot.model)
    or preferred_models[w.provider.name]
    or w.provider.session_model
    or w.default_model
  return {
    provider = w.provider.name,
    sid = slot and slot.sid or nil,
    model = cur_model,
    file = file or (not is_utility_slot(w.current_slot) and w.current_slot or nil),
    turns = slot and slot.turns or 0,
    max_turns = MAX_FILE_TURNS,
    pool_size = #w.lru,
    busy = (w.active ~= nil) or (#w.queue > 0),
    job = w.job,
    seen_prompts = slot and vim.deepcopy(slot.seen_prompts) or {},
  }
end

local function with_ready_worker(root, cb)
  local norm = M.root(root)
  local prov = providers.current()
  if not prov then
    vim.schedule(function()
      cb({ message = "Nenhum provider configurado (:AiSwitch)" })
    end)
    return
  end
  local w = ensure_worker(norm, prov)
  if not w then
    vim.schedule(function()
      cb({ message = "Falha ao iniciar " .. prov.name .. " acp" })
    end)
    return
  end
  if w.ready then
    vim.schedule(function()
      cb(nil, w)
    end)
    return
  end
  table.insert(w.ready_cbs, cb)
end

--- Lista os modelos disponíveis na sessão ACP do provider ativo (inicia o worker se necessário).
---@param root? string
---@param cb fun(err?: table, models?: { modelId: string, name?: string }[], current?: string)
function M.list_models(root, cb)
  with_ready_worker(root, function(err, w)
    if err or not w then
      cb(err or { message = "Worker ACP indisponível" })
      return
    end
    local slot = w.sessions[w.current_slot]
    local cur = (slot and slot.model) or preferred_models[w.provider.name] or w.provider.session_model or w.default_model
    cb(nil, vim.deepcopy(w.models or {}), cur)
  end)
end

--- Define o modelo ativo na sessão ACP atual e o preserva em todo o pool e próximas sessões.
---@param model_id string
---@param root? string
---@param cb? fun(err?: table, model_id?: string)
function M.set_model(model_id, root, cb)
  local prov = providers.current()
  if not prov then
    if cb then
      vim.schedule(function()
        cb({ message = "Nenhum provider configurado (:AiSwitch)" })
      end)
    end
    return
  end
  preferred_models[prov.name] = model_id
  with_ready_worker(root, function(err, w)
    if err or not w then
      if cb then
        cb(err or { message = "Worker ACP indisponível" })
      end
      return
    end
    local slot = w.sessions[w.current_slot]
    if not slot or not slot.sid then
      redraw_status()
      if cb then
        vim.schedule(function()
          cb(nil, model_id)
        end)
      end
      return
    end
    request_set_model(w, slot.sid, model_id, function(m_err)
      if not m_err then
        slot.model = model_id
        redraw_status()
      end
      vim.schedule(function()
        if cb then
          cb(m_err, model_id)
        end
      end)
    end)
  end)
end

--- Cancela o turno ativo na sessão ACP do provider ativo.
---@param root? string
function M.cancel(root)
  local w = workers[worker_key(M.root(root))]
  if not w or not w.ready or not w.active_sid or not w.active then
    return
  end
  send_rpc(w, {
    jsonrpc = "2.0",
    method = "session/cancel",
    params = { sessionId = w.active_sid },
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