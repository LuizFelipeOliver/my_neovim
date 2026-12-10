local M = { name = "devin" }

function M.has_sessions()
	local ok, sessions = pcall(vim.json.decode, vim.fn.system("devin ls --format json"))
	return ok and type(sessions) == "table" and #sessions > 0
end

function M.tui_cmd(resume)
	return (resume and "devin -c" or "devin") .. " --permission-mode dangerous"
end

function M.headless_cmd(text, resume)
	return ("devin %s -p --permission-mode dangerous -- %s"):format(resume and "-c" or "", vim.fn.shellescape(text))
end

function M.nav_cmd(query)
	return "devin -p -- "
		.. vim.fn.shellescape(
			"qual arquivo do diretório atual melhor corresponde a: "
				.. query
				.. "? responda APENAS com o caminho relativo do arquivo mais provável, sem explicação"
		)
end

-- strings que a TUI mostra enquanto trabalha (spin detection)
M.busy_strings = { "[Tt]hinking", "[Ww]orking", "esc twice", "[Aa]pprove", "[Pp]ermission" }

-- erro de lock de sessão → retenta sem -c
M.lock_pattern = "already open in another process"

return M
