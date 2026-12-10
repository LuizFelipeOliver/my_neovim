local term = require("config.module-ai.term")
local send = require("config.module-ai.send").send
local prompt = require("config.module-ai.prompt")
local nav = require("config.module-ai.nav")

local commands = {
	"explique o que este trecho faz, em português, de forma direta",
	"revise este trecho: bugs, edge cases e performance. seja direto",
	"refatore este trecho deixando mais simples, sem mudar o comportamento",
	"escreva testes para este trecho",
	"escreva um post de LinkedIn sobre esta mudança, em português, tom casual",
}

local function sel_ref()
	local s, e = vim.fn.getpos("v")[2], vim.fn.getpos(".")[2]
	if s > e then
		s, e = e, s
	end
	return string.format("%s:%d-%d", vim.fn.expand("%:."), s, e)
end

vim.keymap.set("n", "<leader>ai", term.toggle, { desc = "Toggle AI CLI" })
vim.keymap.set("n", "<leader>ap", prompt.open, { desc = "AI prompt" })
vim.keymap.set("n", "<leader>an", nav.go, { desc = "AI: vai pro arquivo (descreva)" })

vim.keymap.set("x", "<leader>ap", function()
	prompt.open({ sel_ref(), "" })
end, { desc = "AI prompt with selection" })

vim.keymap.set("x", "<leader>ac", function()
	local ref = sel_ref()
	vim.ui.select(commands, { prompt = "comando" }, function(cmd)
		if cmd then
			send(ref .. "\n" .. cmd)
		end
	end)
end, { desc = "AI command on selection" })

local function pseudo_send(ref, scope)
	if vim.fn.expand("%:.") == "" then
		vim.notify("Salve o arquivo primeiro — o devin lê do disco", vim.log.levels.WARN)
		return
	end
	vim.cmd("silent update")
	local ft = vim.bo.filetype
	send(string.format(
		"%s\nos comentários %s descrevem a intenção — implemente/corrija o código%s para cumpri-los, mantendo os comentários como documentação",
		ref,
		scope,
		ft ~= "" and (" em " .. ft) or ""
	))
end

vim.keymap.set("n", "<leader>aP", function()
	pseudo_send(vim.fn.expand("%:."), "deste arquivo (veja o git diff pra saber o que mudou; sem diff, o arquivo inteiro é o escopo)")
end, { desc = "AI: pseudocode → código real" })

vim.keymap.set("x", "<leader>aP", function()
	pseudo_send(sel_ref(), "deste trecho")
end, { desc = "AI: pseudocode → código real (trecho)" })

vim.keymap.set("n", "<leader>af", function()
	pseudo_send(
		string.format("%s:%d", vim.fn.expand("%:."), vim.fn.line(".")),
		"do ponto nesta linha — implemente/corrija apenas ele, sem tocar o resto"
	)
end, { desc = "AI: implementa ponto sob o cursor" })

vim.keymap.set("n", "<leader>ad", function()
	local diags = vim.diagnostic.get(0)
	if #diags == 0 then
		vim.notify("Sem diagnostics neste buffer", vim.log.levels.INFO)
		return
	end
	local lines = { "Diagnostics de " .. vim.fn.expand("%:.") .. ":" }
	for _, d in ipairs(diags) do
		table.insert(
			lines,
			string.format("%s %d:%d: %s", vim.diagnostic.severity[d.severity], d.lnum + 1, d.col + 1, (d.message:gsub("%s+", " ")))
		)
	end
	send(table.concat(lines, "\n"))
end, { desc = "Send buffer diagnostics to AI" })
