---@class InlineCardItem
---@field title? string
---@field kind? string
---@field status? string

---@class InlineCardSpec
---@field provider? string
---@field label string
---@field status string
---@field spinner? string
---@field elapsed string
---@field items? InlineCardItem[]
---@field max_items? integer
---@field done? boolean
---@field err? any
---@field empty_text? string
---@field active_hint? string
---@field done_hint? string

local M = {}

local BAR = "▎"
local DEFAULT_MAX_ITEMS = 5
local DEFAULT_PRIORITY = 200

local function one_line(s)
	return (tostring(s or ""):gsub("[\r\n]+", " "))
end
--- Lê o primeiro atributo de cor (`fg` ou `bg`) disponível nos grupos de highlight informados.
---@param groups string[]
---@param attr "fg"|"bg"
---@return integer?
local function hl_color(groups, attr)
	for _, name in ipairs(groups) do
		local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
		if hl[attr] then
			return hl[attr]
		end
	end
end

--- Monta o highlight de badge com contraste usando o fundo de `Normal` (ou `reverse` se transparente).
---@param accent integer?
---@param contrast integer?
---@return vim.api.keyset.highlight
local function badge_hl(accent, contrast)
	if contrast then
		return { fg = contrast, bg = accent, bold = true }
	end
	return { fg = accent, reverse = true, bold = true }
end

--- Aplica os grupos de highlight do card inline derivando cores do colorscheme ativo e padrões do Neovim.
function M.setup_hl()
	local normal_bg = hl_color({ "Normal" }, "bg")
	local text_fg = hl_color({ "NormalFloat", "Normal" }, "fg")
	local meta_fg = hl_color({ "Comment", "NonText", "LineNr" }, "fg")
	local bg = hl_color({ "NormalFloat", "Pmenu", "CursorLine", "Normal" }, "bg")
	local header_bg = hl_color({ "StatusLineNC", "CursorLine", "Pmenu", "StatusLine" }, "bg") or bg
	local done_bg = hl_color({ "DiffAdd", "DiagnosticVirtualTextOk" }, "bg") or bg
	local error_bg = hl_color({ "DiffDelete", "DiagnosticVirtualTextError", "ErrorMsg" }, "bg") or bg

	local accent = hl_color({ "DiagnosticWarn", "WarningMsg", "Special" }, "fg")
	local title = hl_color({ "Title", "Function", "Identifier" }, "fg")
	local status = hl_color({ "DiagnosticInfo", "Statement", "Type" }, "fg")
	local pending = hl_color({ "DiagnosticHint", "Special" }, "fg")
	local done = hl_color({ "DiagnosticOk", "Added", "DiffAdd", "String" }, "fg")
	local err = hl_color({ "DiagnosticError", "Removed", "ErrorMsg" }, "fg")

	---@type table<string, vim.api.keyset.highlight>
	local highlights = {
		InlineCardBg = { bg = bg },
		InlineCardHeaderBg = { bg = header_bg },
		InlineCardAccent = { fg = accent, bg = bg, bold = true },
		InlineCardHeaderAccent = { fg = accent, bg = header_bg, bold = true },
		InlineCardBadge = badge_hl(accent, normal_bg),
		InlineCardTitle = { fg = title, bg = header_bg, bold = true },
		InlineCardStatus = { fg = status, bg = header_bg, bold = true },
		InlineCardHeaderMeta = { fg = meta_fg, bg = header_bg },
		InlineCardMeta = { fg = meta_fg, bg = bg, italic = true },
		InlineCardText = { fg = text_fg, bg = bg },
		InlineCardToolPending = { fg = pending, bg = bg, bold = true },
		InlineCardToolDone = { fg = done, bg = bg, bold = true },
		InlineCardToolError = { fg = err, bg = bg, bold = true },
		InlineCardDoneBg = { bg = done_bg },
		InlineCardDoneAccent = { fg = done, bg = done_bg, bold = true },
		InlineCardDoneBadge = badge_hl(done, normal_bg),
		InlineCardDoneText = { fg = text_fg, bg = done_bg },
		InlineCardDoneMeta = { fg = meta_fg, bg = done_bg, italic = true },
		InlineCardErrorBg = { bg = error_bg },
		InlineCardErrorAccent = { fg = err, bg = error_bg, bold = true },
		InlineCardErrorBadge = badge_hl(err, normal_bg),
		InlineCardErrorText = { fg = text_fg, bg = error_bg },
		InlineCardErrorMeta = { fg = meta_fg, bg = error_bg, italic = true },
		InlineCardSignActive = { fg = accent, bold = true },
		InlineCardSignDone = { fg = done, bold = true },
		InlineCardSignError = { fg = err, bold = true },
	}

	for name, val in pairs(highlights) do
		vim.api.nvim_set_hl(0, name, val)
	end
end

M.setup_hl()
vim.api.nvim_create_autocmd("ColorScheme", {
	group = vim.api.nvim_create_augroup("UiInlineCardHighlights", { clear = true }),
	callback = M.setup_hl,
})

--- Retorna o ícone e o grupo de highlight semântico para um status de ferramenta/etapa.
---@param status? string
---@return string icon
---@return string hl_group
function M.status_icon(status)
	if status == "completed" then
		return "✓", "InlineCardToolDone"
	elseif status == "failed" or status == "error" then
		return "✕", "InlineCardToolError"
	end
	return "◌", "InlineCardToolPending"
end

--- Anexa um chunk vazio no fim da linha virtual para estender o `bg` até o fim da linha (Neovim 0.13).
---@param chunks [string, string][]
---@param bg_hl string
---@return [string, string][]
local function pad_eol(chunks, bg_hl)
	chunks[#chunks + 1] = { "", bg_hl }
	return chunks
end

--- Constrói as `virt_lines` do card inline com preenchimento full-width (Neovim 0.13).
---@param spec InlineCardSpec
---@return [string, string][][]
function M.build_lines(spec)
	local items = spec.items or {}
	local label = one_line(spec.label)
	local done_hint = spec.done_hint or "SPC a x fechar · SPC a o detalhes"

	if spec.done and spec.err then
		local msg = tostring(spec.err.message or spec.err):gsub("%s+", " ")
		return {
			pad_eol({
				{ BAR .. " ", "InlineCardErrorAccent" },
				{ " ✕ ERR ", "InlineCardErrorBadge" },
				{ " " .. label .. " (" .. spec.elapsed .. ") · ", "InlineCardErrorAccent" },
				{ msg, "InlineCardErrorText" },
				{ "   " .. done_hint, "InlineCardErrorMeta" },
			}, "InlineCardErrorBg"),
		}
	end

	if spec.done then
		return {
			pad_eol({
				{ BAR .. " ", "InlineCardDoneAccent" },
				{ " ✓ DONE ", "InlineCardDoneBadge" },
				{ " " .. label, "InlineCardDoneAccent" },
				{ string.format(" · %s · %d tools", spec.elapsed, #items), "InlineCardDoneText" },
				{ "   " .. done_hint, "InlineCardDoneMeta" },
			}, "InlineCardDoneBg"),
		}
	end

	local spin = spec.spinner or "◈"
	local header = {
		{ BAR .. " ", "InlineCardHeaderAccent" },
	}
	if spec.provider and spec.provider ~= "" then
		header[#header + 1] = { " ◈ " .. one_line(spec.provider) .. " ", "InlineCardBadge" }
		header[#header + 1] = { " ", "InlineCardHeaderBg" }
	end
	header[#header + 1] = { label .. " ", "InlineCardTitle" }
	header[#header + 1] = { string.format("· %s %s ", one_line(spec.status):upper(), spin), "InlineCardStatus" }
	local meta = #items > 0 and string.format("(%s · %d tools)", spec.elapsed, #items) or ("(" .. spec.elapsed .. ")")
	header[#header + 1] = { meta, "InlineCardHeaderMeta" }

	local vlines = { pad_eol(header, "InlineCardHeaderBg") }

	if #items == 0 then
		vlines[#vlines + 1] = pad_eol({
			{ BAR .. "  ", "InlineCardAccent" },
			{ "⋯ " .. (spec.empty_text or "aguardando resposta..."), "InlineCardMeta" },
		}, "InlineCardBg")
	else
		local max_items = spec.max_items or DEFAULT_MAX_ITEMS
		local start_idx = math.max(1, #items - max_items + 1)
		for i = start_idx, #items do
			local item = items[i]
			local icon, icon_hl = M.status_icon(item.status)
			vlines[#vlines + 1] = pad_eol({
				{ BAR .. "  ", "InlineCardAccent" },
				{ icon .. " ", icon_hl },
				{ one_line(item.title or item.kind or "tool"), "InlineCardText" },
			}, "InlineCardBg")
		end
	end

	vlines[#vlines + 1] = pad_eol({
		{ BAR .. "  ", "InlineCardAccent" },
		{ spec.active_hint or "SPC a x cancelar · SPC a o expandir", "InlineCardMeta" },
	}, "InlineCardBg")

	return vlines
end

--- Monta as opções de extmark (`virt_lines`, `virt_lines_overflow = "wrap"`, `sign_text`) para Neovim 0.13.
---@param spec InlineCardSpec
---@param id? integer
---@return vim.api.keyset.set_extmark
function M.extmark_opts(spec, id)
	local sign_text = spec.spinner or "◈"
	local sign_hl = "InlineCardSignActive"
	if spec.done and spec.err then
		sign_text = "✕"
		sign_hl = "InlineCardSignError"
	elseif spec.done then
		sign_text = "✓"
		sign_hl = "InlineCardSignDone"
	end

	---@type vim.api.keyset.set_extmark
	local opts = {
		virt_lines = M.build_lines(spec),
		virt_lines_above = false,
		virt_lines_overflow = "wrap",
		sign_text = sign_text,
		sign_hl_group = sign_hl,
		priority = DEFAULT_PRIORITY,
	}
	if id then
		opts.id = id
	end
	return opts
end

--- Renderiza ou atualiza o card inline como extmark abaixo de `row` (0-based).
---@param buf integer
---@param ns integer
---@param row integer
---@param spec InlineCardSpec
---@param id? integer
---@return integer extmark_id
function M.render(buf, ns, row, spec, id)
	return vim.api.nvim_buf_set_extmark(buf, ns, row, 0, M.extmark_opts(spec, id))
end

return M
