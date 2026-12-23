---@alias SplitPosition "right"|"left"|"top"|"bottom"|"center"

local BORDER = 2
local states = {}

--- Calcula a área útil do editor (acima da cmdline e statusline) para janelas flutuantes.
---@return integer cols
---@return integer lines
local function editor_bounds()
	local status = vim.o.laststatus > 0 and 1 or 0
	return math.max(1, vim.o.columns), math.max(1, vim.o.lines - vim.o.cmdheight - status)
end

--- Calcula posição e dimensões responsivas da janela flutuante para a âncora informada.
---@param position? SplitPosition
---@param width? integer Largura a preservar dentro dos limites da tela (padrão: 45% da largura).
---@param height? integer Altura a preservar dentro dos limites da tela (padrão: 90% da altura útil).
---@return vim.api.keyset.win_config
local function win_layout(position, width, height)
	local cols, lines = editor_bounds()
	local max_w, max_h = math.max(1, cols - BORDER), math.max(1, lines - BORDER)
	local w = math.min(max_w, math.max(1, width or math.floor(cols * 0.45)))
	local h = math.min(max_h, math.max(1, height or math.floor(max_h * 0.9)))
	local col = ({
		left = 0,
		right = math.max(0, cols - w - BORDER),
	})[position] or math.max(0, math.floor((cols - w - BORDER) / 2))
	local row = ({
		top = 0,
		left = 0,
		right = 0,
		bottom = math.max(0, lines - h - BORDER),
	})[position] or math.max(0, math.floor((lines - h - BORDER) / 2))
	return { relative = "editor", width = w, height = h, row = row, col = col }
end

--- Calcula opções da janela flutuante (45% largura, 90% altura útil, mantendo âncora responsiva).
---@param position? SplitPosition
---@return vim.api.keyset.win_config
local function win_opts(position)
	local opts = win_layout(position)
	opts.style = "minimal"
	opts.border = "rounded"
	return opts
end

--- Mantém uma janela flutuante alinhada à sua âncora após redimensionamentos da tela ou janela.
---@param st table
---@param keep_size? boolean Se true, preserva largura/altura atuais (clamped à tela) e apenas realinha.
local function sync_win(st, keep_size)
	if not (st.win and vim.api.nvim_win_is_valid(st.win)) then
		st.win = nil
		return
	end
	local cfg = vim.api.nvim_win_get_config(st.win)
	if cfg.relative == "" then
		return
	end
	local layout = win_layout(st.position, keep_size and cfg.width or nil, keep_size and cfg.height or nil)
	if cfg.width == layout.width and cfg.height == layout.height and cfg.row == layout.row and cfg.col == layout.col then
		return
	end
	vim.api.nvim_win_set_config(st.win, layout)
end

local resize_group = vim.api.nvim_create_augroup("window_split_float_responsive", { clear = true })

vim.api.nvim_create_autocmd("VimResized", {
	group = resize_group,
	callback = function()
		for _, st in pairs(states) do
			sync_win(st, false)
		end
	end,
})

vim.api.nvim_create_autocmd("WinResized", {
	group = resize_group,
	callback = function()
		local resized = vim.v.event.windows or {}
		for _, st in pairs(states) do
			if st.win and vim.tbl_contains(resized, st.win) then
				sync_win(st, true)
			end
		end
	end,
})

local function resolve_ft(ft)
	if type(ft) ~= "string" or ft == "" then
		return nil
	end
	local clean = ft:lower():gsub("^%.", "")
	return vim.filetype.match({ filename = "a." .. clean }) or clean
end

local function new_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "hide"
	return buf
end

local function open_and_sync(st, open, init)
	local function open_wrapped(buf)
		local w = open(buf)
		vim.wo[w].wrap = true
		vim.wo[w].linebreak = true
		vim.wo[w].breakindent = true
		vim.wo[w].statuscolumn = "  "
		return w
	end
	if st.buf and vim.api.nvim_buf_is_valid(st.buf) then
		st.win = open_wrapped(st.buf)
		return
	end
	local scratch = new_buf()
	st.buf = scratch
	st.win = open_wrapped(scratch)
	init(st)
	local cur = vim.api.nvim_win_is_valid(st.win) and vim.api.nvim_win_get_buf(st.win)
	if cur and cur ~= scratch then
		st.buf = cur
		if vim.api.nvim_buf_is_valid(scratch) then
			pcall(vim.api.nvim_buf_delete, scratch, { force = true })
		end
	end
end

-- montar os tipos dessa forma para eu ter o controle melhor dos tipos que sao aceitos
local type_window = {
	terminal = function(st, open, cmd)
		local alive = st.job and st.buf and vim.api.nvim_buf_is_valid(st.buf)
		if not alive then
			if st.buf and vim.api.nvim_buf_is_valid(st.buf) then
				pcall(vim.api.nvim_buf_delete, st.buf, { force = true })
			end
			st.buf = new_buf()
		end
		st.win = open(st.buf)
		if not alive then
			local job = vim.fn.jobstart(cmd or vim.o.shell, {
				term = true,
				on_exit = function()
					st.job = nil
				end,
			})
			st.job = job > 0 and job or nil
		end
		vim.cmd.startinsert()
	end,
	buffer = function(st, open, cmd, typeBuffer, origin_win)
		local ft = resolve_ft(typeBuffer)
		if type(cmd) == "number" and vim.api.nvim_buf_is_valid(cmd) then
			st.buf = cmd
		end
		open_and_sync(st, open, function()
			if ft then
				vim.bo[st.buf].filetype = ft
			end
			if type(cmd) == "function" then
				cmd(st.buf, st.win)
			elseif type(cmd) == "string" and cmd ~= "" then
				vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.expand(cmd)))
			end
		end)
		if ft and vim.api.nvim_buf_is_valid(st.buf) and vim.bo[st.buf].filetype ~= ft then
			vim.bo[st.buf].filetype = ft
		end
		if ft == "markdown" and vim.api.nvim_buf_is_valid(st.buf) and vim.api.nvim_win_is_valid(st.win) then
			require("config.ui.file_nav").setup_markdown(st.buf, st.win, { target_win = origin_win })
		end
	end,
	command = function(st, open, cmd)
		open_and_sync(st, open, function()
			if type(cmd) == "string" and cmd ~= "" then
				vim.cmd(cmd)
			elseif type(cmd) == "function" then
				cmd(st.buf, st.win)
			end
		end)
	end,
}

function window_split_float(win_type, command, position, typeBuffer)
	--create a window
	--type = termial ou qualquer outro tipo
	--command = o comando que pode ser rodade la dentro
	--position e a positção que ele pode colocado
	--ele sempre deve ser flutoante
	--tamanho semrpe sera o mesmo nao importa o que seja
	--ele deve ser feito em um formato de toggle quando chama a primeira vez ele abra caso esta aberto ele fecha
	--nao teve ter nenhum atalho isso e sometne uma helper para eu criar outras coisa
	local handler = type_window[win_type]
	if not handler then
		local keys = vim.tbl_keys(type_window)
		table.sort(keys)
		vim.notify(
			string.format(
				"window_split_float: tipo inválido %q (aceitos: %s)",
				tostring(win_type),
				table.concat(keys, ", ")
			),
			vim.log.levels.ERROR
		)
		return nil, nil
	end

	local info = type(command) == "function" and debug.getinfo(command, "Sl")
	local cmd_key = info and (info.source .. ":" .. info.linedefined) or vim.inspect(command)
	local key = string.format("%s\0%s\0%s\0%s", win_type, cmd_key, position or "center", tostring(typeBuffer))
	local st = states[key] or {}
	states[key] = st
	st.position = position

	if st.win and vim.api.nvim_win_is_valid(st.win) then
		vim.api.nvim_win_close(st.win, true)
		st.win = nil
		return nil, st.buf
	end

	local origin_win = vim.api.nvim_get_current_win()
	handler(st, function(buf)
		return vim.api.nvim_open_win(buf, true, win_opts(position))
	end, command, typeBuffer, origin_win)

	return st.win, st.buf
end

return window_split_float
