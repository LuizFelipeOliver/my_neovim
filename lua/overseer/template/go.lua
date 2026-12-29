return require("config.overseer_helper")("go.mod", {
	["go: run"] = "go run .",
	["go: test"] = "go test ./...",
})
