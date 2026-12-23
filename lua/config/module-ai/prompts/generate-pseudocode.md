<!--
help do create the instrution do generate de code usign the base a pseudocode
the idea is the I write in the file a example of the int the file itsel and them generate the code using the instrution in comments and tranform in a documentation,
is need to use the doc type like @param @type
the code need to be generate using kind the best feature os the language, using sintaxe sugar when possible and respect the contract generate
-->

# Implement from Pseudocode & Tags

- **Reading**: When code snippets are shown below, skip `read_file` on that file unless you need lines outside the shown range. Skip `git status`/`git diff` and formatter lookups when targets are provided.
- **Probing**: Batch independent checks into 1 shell command. Avoid repeated probes across turns or reading large runtime/dep files in full; use targeted `grep`/ranges.
- **Implement**: Turn inline pseudocode, skeletons, comments, and ALL `@ai`/`@err` targets into minimal, idiomatic code honoring neighboring patterns and contracts (YAGNI, KISS, guard clauses/early returns; avoid O(n²) scans or I/O in loops on growing collections). Never skip a target.
- **Docs & Cleanup**: Replace resolved `@ai`/`@err` and instruction comments with concise function-level doc annotations (`@param`, `@type`, `@return`). Zero `@ai`/`@err` tags may remain in target file(s).
- **Verify**: Edit only target file(s); never invent symbols or ask questions. When `lsp: active` is noted (or for trivial 1–3 line edits), skip syntax/compile checks and only run `run_command` if behavioral/unit tests are needed; otherwise run at most 1 fast check. Keep reasoning concise.
