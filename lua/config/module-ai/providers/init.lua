local M = {}

local STATE_FILE = vim.fn.stdpath("state") .. "/module-ai-provider.json"

local function load_saved_provider()
  if vim.fn.filereadable(STATE_FILE) ~= 1 then
    return nil
  end
  local ok, data = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(STATE_FILE), "\n"))
  end)
  local name = ok and type(data) == "table" and data.provider
  return (type(name) == "string" and name ~= "") and name or nil
end

local function save_provider(name)
  vim.fn.mkdir(vim.fs.dirname(STATE_FILE), "p")
  pcall(vim.fn.writefile, { vim.json.encode({ provider = name }) }, STATE_FILE)
end

local active = load_saved_provider()

local function providers_dir()
  local src = debug.getinfo(1, "S").source:sub(2)
  return vim.fs.dirname(src)
end

--- Lista os nomes dos adapters disponíveis em `providers/*.lua`.
---@return string[]
function M.list()
  local paths = vim.fn.globpath(providers_dir(), "*.lua", false, true)
  local names = {}
  for _, path in ipairs(paths) do
    local name = vim.fn.fnamemodify(path, ":t:r")
    if name ~= "init" then
      table.insert(names, name)
    end
  end
  table.sort(names)
  return names
end

--- Carrega um adapter pelo nome.
---@param name string
---@return table?, string?
function M.get(name)
  if type(name) ~= "string" or name == "" then
    return nil, "Nome de provider inválido"
  end
  local ok, mod = pcall(require, "config.module-ai.providers." .. name)
  if not ok or type(mod) ~= "table" or type(mod.cmd) ~= "function" then
    return nil, "Provider não encontrado: " .. tostring(name)
  end
  return mod
end

--- Retorna o adapter atualmente ativo (ou `nil` se nenhum foi selecionado).
---@return table?
function M.current()
  if not active then
    return nil
  end
  return M.get(active)
end

--- Troca o provider ACP ativo após validar sua existência e executável.
---@param name string
---@return boolean ok, table|string result_or_err
function M.set(name)
  local adapter, err = M.get(name)
  if not adapter then
    return false, err
  end
  local bin = adapter.cmd()[1]
  if vim.fn.executable(bin) ~= 1 then
    return false, string.format("Executável %q não encontrado no PATH", tostring(bin))
  end
  active = name
  save_provider(name)
  return true, adapter
end

return M