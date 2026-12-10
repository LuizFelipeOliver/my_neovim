local provider = require("config.module-ai.provider")

local state = { buf = nil, win = nil, job = nil }

local function ensure_job()
	if state.job and state.buf and vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	if not provider.tui_cmd then
		vim.notify(provider.name .. " não tem TUI interativa", vim.log.levels.WARN)
		return
	end
	state.buf = vim.api.nvim_create_buf(false, true)
	state.job = vim.api.nvim_buf_call(state.buf, function()
		return vim.fn.jobstart(provider.tui_cmd(provider.has_sessions()), {
			term = true,
			on_exit = function()
				state.job = nil
			end,
		})
	end)
end

local function open()
	if state.win and vim.api.nvim_win_is_valid(state.win) then
		vim.api.nvim_win_close(state.win, true)
	end
	ensure_job()

	local width = math.floor(vim.o.columns * 0.45)
	state.win = vim.api.nvim_open_win(state.buf, false, {
		relative = "editor",
		row = 0,
		col = vim.o.columns - width - 2, -- -2: border lives outside `width`
		width = width,
		height = math.floor(vim.o.lines * 0.9),
		style = "minimal",
		border = "rounded",
		title = " " .. provider.name .. " · " .. vim.fn.fnamemodify(vim.fn.getcwd(), ":t") .. " ",
	})

	vim.keymap.set("n", "q", function()
		vim.api.nvim_win_close(state.win, true)
	end, { buffer = state.buf, desc = "Close AI window" })

	vim.keymap.set("t", "<Esc><Esc>", function()
		vim.api.nvim_win_close(state.win, true)
	end, { buffer = state.buf, desc = "Close AI window" })
end

local function toggle()
	if not (state.win and vim.api.nvim_win_is_valid(state.win)) then
		open()
	elseif vim.api.nvim_get_current_win() == state.win then
		vim.api.nvim_win_close(state.win, true)
		state.win = nil
	else
		vim.api.nvim_set_current_win(state.win)
		vim.cmd.startinsert()
	end
end

return { toggle = toggle, state = state }
