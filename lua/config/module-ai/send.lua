local term = require("config.module-ai.term")
local provider = require("config.module-ai.provider")

local history = {}

local frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local spin = { i = 0, buf = nil, win = nil, timer = nil }
local watch = nil

local function spin_start()
	if spin.timer then
		return
	end
	if not (spin.buf and vim.api.nvim_buf_is_valid(spin.buf)) then
		spin.buf = vim.api.nvim_create_buf(false, true)
	end
	if not (spin.win and vim.api.nvim_win_is_valid(spin.win)) then
		spin.win = vim.api.nvim_open_win(spin.buf, false, {
			relative = "editor",
			row = vim.o.lines - 4,
			col = vim.o.columns - 3,
			width = 1,
			height = 1,
			style = "minimal",
			border = "rounded",
		})
	end
	spin.timer = vim.uv.new_timer()
	spin.timer:start(0, 100, vim.schedule_wrap(function()
		spin.i = spin.i % #frames + 1
		vim.api.nvim_buf_set_lines(spin.buf, 0, -1, false, { frames[spin.i] })
	end))
end

local function spin_stop()
	if spin.timer then
		spin.timer:stop()
		spin.timer:close()
		spin.timer = nil
	end
	if spin.win and vim.api.nvim_win_is_valid(spin.win) then
		vim.api.nvim_win_close(spin.win, true)
	end
end

local function watch_busy()
	if watch then
		watch:stop()
		watch:close()
	end
	local ticks, seen = 0, false
	local state = term.state
	watch = vim.uv.new_timer()
	watch:start(500, 500, vim.schedule_wrap(function()
		ticks = ticks + 1
		local busy = false
		if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
			local n = vim.api.nvim_buf_line_count(state.buf)
			local tail = table.concat(vim.api.nvim_buf_get_lines(state.buf, math.max(0, n - 15), n, false), "\n")
			for _, pat in ipairs(provider.busy_strings or {}) do
				if tail:find(pat) then
					busy = true
					break
				end
			end
		end
		if busy then
			seen = true
			spin_start()
		elseif seen then
			watch:stop()
			watch:close()
			watch = nil
			spin_stop()
			vim.cmd("silent! checktime")
			vim.notify("devin finalizou", vim.log.levels.INFO)
		elseif ticks > 30 then
			watch:stop()
			watch:close()
			watch = nil
		end
	end))
end

local sending = false
local send_queue = {}

-- -c só abre se nenhum processo segura a sessão; roda um por vez e,
-- se outro processo travar tudo, retenta com sessão nova
local function pump()
	if sending or #send_queue == 0 then
		return
	end
	sending = true
	local text = table.remove(send_queue, 1)

	local function spawn(resume)
		local cmd = provider.headless_cmd(text, resume)
		local err = {}
		spin_start()
		vim.fn.jobstart(cmd, {
			stderr_buffered = true,
			on_stderr = function(_, data)
				err = data
			end,
			on_exit = function(_, code)
				local msg = table.concat(err, "\n")
				if code ~= 0 and resume and provider.lock_pattern and msg:find(provider.lock_pattern, 1, true) then
					spawn(false)
					return
				end
				vim.schedule(function()
					spin_stop()
					vim.cmd("silent! checktime")
					if code == 0 then
						vim.notify("devin finalizou", vim.log.levels.INFO)
					else
						vim.notify("devin falhou (" .. code .. "): " .. msg, vim.log.levels.ERROR)
					end
					sending = false
					pump()
				end)
			end,
		})
	end

	spawn(provider.has_sessions())
end

local function send(text)
	table.insert(history, text)
	if term.state.job then
		-- TUI aberta: manda pelo terminal
		vim.api.nvim_chan_send(term.state.job, text)
		vim.defer_fn(function()
			if term.state.job then
				vim.api.nvim_chan_send(term.state.job, "\r")
			end
		end, 200)
		watch_busy()
		return
	end

	table.insert(send_queue, text)
	pump()
end

return { send = send, history = history, spin_start = spin_start, spin_stop = spin_stop }
