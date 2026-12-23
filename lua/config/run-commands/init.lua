local filetype_crr = "config.run-commands." .. vim.bo.filetype .. "_c"

local ok, module = pcall(require, filetype_crr)

if not ok then
	vim.notify("Module of: " .. vim.bo.filetype, vim.log.levels.WARN)
	return
end

function execute_commnad()
	vim.system({ "bash", "-c", module.init }, { text = true }, function(obj)
		vim.schedule(function()
			if obj.code == 0 then
				print("commnnd: " .. vim.trim(obj.stdout))
			else
				vim.notify(obj.stderr, vim.log.levels.ERROR)
			end
		end)
	end)
end

vim.api.nvim_create_user_command("CC", function()
	vim.ui.select(vim.tbl_keys(module), { prompt = "Comandos" }, function(choice)
		print(choice)
	end)
end, {})
