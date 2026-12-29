return require("config.overseer_helper")("platformio.ini", {
	["pio: build"] = "pio run",
	["pio: upload"] = "pio run -t upload",
	["pio: monitor"] = "pio device monitor",
	["pio: lsp"] = "pio run -t compiledb",
	["pio: clean"] = "pio run -t clean",
}, {
	["pio: init bluepill (stm32cube)"] = 'pio project init --board bluepill_f103c8 -O "framework=stm32cube" -O "upload_protocol=stlink" && pio run -t compiledb',
	["pio: listar placas stm32"] = "pio boards stm32",
})
