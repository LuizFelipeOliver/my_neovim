local M = {}

local lang_aliases = {
  typescriptreact = "typescript",
  javascriptreact = "javascript",
}

local function prompts_dir()
  local src = debug.getinfo(1, "S").source:sub(2)
  return vim.fs.dirname(src) .. "/prompts"
end

local function skills_dir()
  return prompts_dir() .. "/skill"
end

local function read_clean(path)
  if vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  local raw = table.concat(vim.fn.readfile(path), "\n")
  local cleaned = vim.trim(raw:gsub("^%s*<!%-%-.-%-%->%s*", ""))
  return cleaned ~= "" and cleaned or nil
end

local function read_mode(path)
  if vim.fn.filereadable(path) ~= 1 then
    return "edit"
  end
  local raw = table.concat(vim.fn.readfile(path, "", 10), "\n")
  local header = raw:match("^%s*<!%-%-(.-)%-%->")
  local m = header and header:match("mode:%s*(%w+)")
  if m == "navigate" or m == "answer" or m == "edit" then
    return m
  end
  return "edit"
end

local function load_from_path(path, label)
  if vim.fn.filereadable(path) ~= 1 then
    return nil, "Não encontrado: " .. tostring(label)
  end
  local cleaned = read_clean(path)
  if not cleaned then
    return nil, "Arquivo vazio: " .. tostring(label)
  end
  return cleaned
end

local function build_from_path(path, label, context, ft)
  local body, err = load_from_path(path, label)
  if not body then
    return nil, err
  end
  local lang_rules = M.load_lang(ft)
  if lang_rules then
    body = body .. "\n\nLanguage rules (" .. ft .. "):\n" .. lang_rules
  end
  local ctx = vim.trim(context or "")
  if ctx == "" then
    return body
  end
  return body .. "\n\n" .. ctx
end

--- Lista apenas as skills executáveis criadas pelo usuário em `prompts/skill/*.md`.
---@return { name: string, path: string }[]
function M.list_skills()
  local paths = vim.fn.globpath(skills_dir(), "*.md", false, true)
  local items = {}
  for _, path in ipairs(paths) do
    if vim.fn.filereadable(path) == 1 then
      table.insert(items, {
        name = vim.fn.fnamemodify(path, ":t:r"),
        path = path,
      })
    end
  end
  table.sort(items, function(a, b)
    return a.name < b.name
  end)
  return items
end

--- Retorna o modo de execução de uma skill (`navigate`, `answer` ou `edit`).
---@param name string
---@return "navigate"|"answer"|"edit"
function M.skill_mode(name)
  return read_mode(string.format("%s/%s.md", skills_dir(), name))
end

--- Combina contexto, skill do usuário e regras da linguagem.
---@param name string
---@param context? string
---@param ft? string
---@return string?, string?
function M.build_skill(name, context, ft)
  return build_from_path(string.format("%s/%s.md", skills_dir(), name), "skill/" .. tostring(name), context, ft)
end

--- Lê regras opcionais da linguagem em `prompts/langs/<ft>.md`.
---@param ft? string
---@return string?
function M.load_lang(ft)
  if type(ft) ~= "string" or ft == "" then
    return nil
  end
  local name = lang_aliases[ft] or ft
  return read_clean(string.format("%s/langs/%s.md", prompts_dir(), name))
end

--- Combina contexto, prompt interno e regras específicas do filetype atual.
---@param name string
---@param context? string
---@param ft? string
---@return string?, string?
function M.build(name, context, ft)
  return build_from_path(string.format("%s/%s.md", prompts_dir(), name), name, context, ft)
end

return M