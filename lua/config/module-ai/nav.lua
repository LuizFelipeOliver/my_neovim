local prompt = require("config.module-ai.prompt")
local send_mod = require("config.module-ai.send")
local provider = require("config.module-ai.provider")

-- caminho barato primeiro: símbolo do LSP; devin só pra query vaga
local function lsp_jump(query)
	local params = { query = query }
	for _, res in pairs(vim.lsp.buf_request_sync(0, "workspace/symbol", params, 1000) or {}) do
		local items = res.result or {}
		if #items > 0 then
			vim.lsp.util.show_document(items[1].location, "utf-16")
			return true
		end
	end
	return false
end

local function go()
	prompt.open(nil, function(query)
		if lsp_jump(query) then
			return
		end
		send_mod.spin_start()
		local out = {}
		vim.fn.jobstart(provider.nav_cmd(query), {
			stdout_buffered = true,
			on_stdout = function(_, data)
				out = data
			end,
			on_exit = function()
				vim.schedule(function()
					send_mod.spin_stop()
					local path
					for _, l in ipairs(out) do
						l = vim.trim(l:gsub("^[`'\"]+", ""):gsub("[`'\"]+$", ""))
						if l ~= "" then
							path = l
							break
						end
					end
					local lnum
					if path then
						local file
						file, lnum = path:match("^(.-):(%d+)$") -- devin pode responder arquivo:linha
						path = file or path
					end
					if path and vim.fn.filereadable(path) == 1 then
						vim.cmd("edit " .. vim.fn.fnameescape(path))
						if lnum then
							vim.cmd("normal! " .. lnum .. "G")
						end
					else
						vim.notify("devin não achou arquivo pra: " .. query, vim.log.levels.WARN)
					end
				end)
			end,
		})
	end)
end

return { go = go }
