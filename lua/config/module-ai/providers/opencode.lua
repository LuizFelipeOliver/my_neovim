return {
	name = "opencode",
	label = "OPENCODE",
	cmd = function()
		return { "opencode", "acp" }
	end,
	session_mode = "build",
	session_model = "llama/Qwen3.5-9B-Sem-Censura",
	model_config_id = "model",
}
