<!--
help do create the instrution do generate de code usign the base a pseudocode
the idea is the I write in the file a example of the int the file itsel and them generate the code using the instrution in comments and tranform in a documentation,
is need to use the doc type like @param @type
the code need to be generate using kind the best feature os the language, using sintaxe sugar when possible and respect the contract generate
-->

# Implement from Pseudocode & Tags

- **Scope & Reading**: Read ONLY the target file (skip `read_file` completely when the entire file or needed range is already shown below) and modules directly imported or named by the target. Never scan unrelated repo files, plugins, or lockfiles to "learn patterns", and skip `git status`/`git diff`.
- **Minimal Code (No Over-Engineering)**: Write the smallest, flattest code that directly resolves each `@ai`/`@err` target (YAGNI, KISS). Keep simple top-level scripts flat — never wrap inline code into new helper functions, classes, or abstractions unless the target asks for one or is already a function/class. Do not stack defensive guards for unrequested edge cases.
- **Ambiguity & Speed**: If a target asks what is wrong or has multiple possible causes, pick the single most direct fix from the code and its direct imports; do NOT speculate across hypotheses in long reasoning loops or spawn headless editors/REPLs to probe. Aim to edit in 1–2 turns.
- **Docs & Cleanup**: Remove EVERY `@ai`/`@err` tag and instruction comment from target file(s). Add concise doc annotations (`@param`, `@type`, `@return`) ONLY on functions/types being defined or modified — never create extra functions or types just to add doc tags.
- **Verify**: Edit only target file(s); never invent symbols or ask questions. When `lsp: active` is noted (or for small edits), run ZERO shell commands (`run_command`); otherwise run at most 1 fast check. Keep reasoning concise.
