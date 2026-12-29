return {
	"stevearc/overseer.nvim",
	---@module 'overseer'
	---@type overseer.SetupOpts
	cmd = { "OverseerRun", "OverseerToggle", "OverseerOpen", "OverseerTaskAction", "OverseerShell", "OverseerInfo" },
	opts = {
		form = { border = "rounded" },
		task_win = { border = "rounded" },
		task_list = {
			direction = "bottom",
			min_height = 10,
			max_height = { 20, 0.3 },
		},
	},
	keys = {
		{ "<leader>rr", "<cmd>OverseerRun<cr>", desc = "Overseer: Run task" },
		{ "<leader>rt", "<cmd>OverseerToggle<cr>", desc = "Overseer: Toggle lista" },
		{ "<leader>ra", "<cmd>OverseerTaskAction<cr>", desc = "Overseer: Action na task" },
		{ "<leader>rs", "<cmd>OverseerShell<cr>", desc = "Overseer: Shell command" },
		{ "<leader>rl", "<cmd>OverseerRestartLast<cr>", desc = "Overseer: Repetir última task" },
	},
	config = function(_, opts)
		local overseer = require("overseer")
		overseer.setup(opts)

		vim.api.nvim_create_user_command("OverseerRestartLast", function()
			local task_list = require("overseer.task_list")
			local tasks = overseer.list_tasks({
				status = {
					overseer.STATUS.SUCCESS,
					overseer.STATUS.FAILURE,
					overseer.STATUS.CANCELED,
				},
				sort = task_list.sort_finished_recently,
			})
			if vim.tbl_isempty(tasks) then
				vim.notify("Nenhuma task recente", vim.log.levels.WARN)
			else
				overseer.run_action(tasks[1], "restart")
			end
		end, {})
	end,
}
