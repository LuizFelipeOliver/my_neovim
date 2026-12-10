local send_mod = require("config.module-ai.send")

local function open(prefill, on_submit)
	local buf = vim.api.nvim_create_buf(false, true)
	local width = math.floor(vim.o.columns * 0.5)
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		row = vim.o.lines - 4,
		col = math.floor((vim.o.columns - width) / 2),
		width = width,
		height = 1,
		style = "minimal",
		border = "rounded",
		title = " devin ",
		footer = " ⏎ envia · <C-j> nova linha · ↑↓ histórico · <Esc> sai ",
	})
	vim.wo[win].wrap = true

	if prefill then
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, prefill)
		vim.api.nvim_win_set_cursor(win, { #prefill, 0 })
	end

	local history = send_mod.history
	local hist_i = #history + 1

	local function close()
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
		vim.cmd.stopinsert()
	end

	vim.keymap.set({ "i", "n" }, "<CR>", function()
		local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
		close()
		if text ~= "" then
			(on_submit or send_mod.send)(text)
		end
	end, { buffer = buf, desc = "Send prompt" })

	vim.keymap.set("i", "<C-j>", "<CR>", { buffer = buf, desc = "New line" })
	vim.keymap.set({ "i", "n" }, "<Esc>", close, { buffer = buf, desc = "Cancel prompt" })

	local function hist_nav(delta)
		local i = math.max(1, math.min(hist_i + delta, #history + 1))
		if i == hist_i then
			return
		end
		hist_i = i
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(history[i] or "", "\n"))
	end

	vim.keymap.set({ "i", "n" }, "<Up>", function()
		hist_nav(-1)
	end, { buffer = buf, desc = "Older prompt" })
	vim.keymap.set({ "i", "n" }, "<Down>", function()
		hist_nav(1)
	end, { buffer = buf, desc = "Newer prompt" })

	vim.cmd.startinsert()
end

return { open = open }
