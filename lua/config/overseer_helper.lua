local project_roots = {
	"platformio.ini",
	"CMakeLists.txt",
	"package.json",
	"composer.json",
	"go.mod",
	"Cargo.toml",
}

---@param marker string|string[]|nil Arquivo(s) da raiz do projeto (ou nil para comando global)
---@param cmds table<string, string> Comandos quando o projeto já existe
---@param init_cmds? table<string, string> Comandos pré-prontos para iniciar projeto em pasta vazia
---@return overseer.TemplateFileProvider
return function(marker, cmds, init_cmds)
	return {
		generator = function(opts)
			local cwd = vim.fn.getcwd()
			local active = cmds

			if marker then
				local found = vim.fs.find(marker, { upward = true, path = opts.dir })[1]
				if found then
					cwd = vim.fs.dirname(found)
				elseif init_cmds and not vim.fs.root(opts.dir, project_roots) then
					active = init_cmds
				else
					return "Projeto não detectado"
				end
			end

			return vim.iter(active)
				:map(function(name, cmd)
					return cmd ~= ""
							and {
								name = name,
								builder = function()
									return {
										name = name,
										cmd = cmd,
										cwd = cwd,
										components = { { "open_output", on_start = "always" }, "default" },
									}
								end,
							}
						or nil
				end)
				:totable()
		end,
	}
end
