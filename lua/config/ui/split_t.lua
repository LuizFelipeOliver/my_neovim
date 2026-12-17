local states = {}

--- Calcula opções da janela flutuante (45% largura, 90% altura, ancorada no topo).
---@param position? "right"|"left"|"top"|"bottom"|"center"
---@return vim.api.keyset.win_config
local function win_opts(position)
  local cols, lines = vim.o.columns, math.max(1, vim.o.lines - vim.o.cmdheight - 2)
  local w, h = math.max(1, math.floor(cols * 0.45)), math.max(1, math.floor(lines * 0.9))
  local mc = math.max(0, math.floor((cols - w - 2) / 2))
  local col = ({
    right = math.max(0, cols - w - 2),
    left = 0,
  })[position] or mc
  return { relative = "editor", style = "minimal", border = "rounded", width = w, height = h, row = 0, col = col }
end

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
