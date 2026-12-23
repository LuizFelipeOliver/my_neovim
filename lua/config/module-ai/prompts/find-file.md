<!-- mode: navigate -->
# Find File in Repository

- **Read-only**: Do NOT create, edit, or modify any files.
- **Fast path**: If `repository files` are listed below and the semantic match is clear from paths/names, reply in 1 turn with ZERO tool calls. Run a single `rg` command only if inspecting file contents or finding a specific line number is needed.
- **Output**: Reply ONLY with 1 to 4 ranked lines (most relevant first, 1 line when unambiguous): `<relative_path>[:<line>] | <3-8 word reason>`. No markdown fences, no bullets, no extra text.