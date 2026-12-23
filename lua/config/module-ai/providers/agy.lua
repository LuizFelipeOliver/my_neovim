return {
  name = "agy",
  label = "AGY",
  cmd = function()
    return {
      "agy",
      "acp",
      "--stdio",
      "--dangerously-skip-permissions",
      "--include-default-customizations=false",
    }
  end,
  session_model = "gemini-4-carbon-medium",
}