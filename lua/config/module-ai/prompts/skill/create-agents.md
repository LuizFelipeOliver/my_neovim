<!--
help me in this file to creata a instrutions to AI agent generate the Agent.md(Claude.md if necessary)
the file need to explait what is need to do for create the file with the best way, ask me somo question in this file to know any question you have to continues
-->

# Generate Repository Agent Instructions

Create an instruction file at the root of the current repository in **one non-interactive pass**. Always write in **English**.

## 1. Check Target File (Skip if Already Present)

- Choose the filename matching the agent you are running as:
  - `CLAUDE.md` if running as Claude Code.
  - `AGENTS.md` otherwise.
- Check the repository root for **either** `AGENTS.md` or `CLAUDE.md`.
- **If either file already exists, stop immediately**: do not create, edit, or overwrite anything. Report which file already exists and finish as complete.

## 2. Inspect the Repository (One Pass)

Gather only verified facts without asking the user any questions:
- Top-level directory layout and key entry points.
- Package/build/task manifests (e.g., `package.json`, `Makefile`, `pyproject.toml`, `Cargo.toml`, `go.mod`, CI workflows) to find real dev, build, lint, and test commands.
- Linter, formatter, and type-check configurations.
- Recent commit style and active conventions via `git log -n 10 --oneline` (if git is initialized).

## 3. Write the File (Lean: ~50–100 Lines)

Write concise, high-signal instructions covering these sections:

1. **Project Overview** (2–3 lines): tech stack, runtime/language versions, and main purpose.
2. **Commands**: exact copy-pasteable commands for setup, dev/run, build, lint/format, and tests (including how to run a single test if supported). Only list commands verified in step 2.
3. **Architecture Map**: short bullet list of top-level modules/directories and where key logic lives (no full file trees).
4. **Conventions & Gotchas**: naming, style rules, environment variables/prerequisites, non-obvious behaviors, and files or generated artifacts never to edit manually.
5. **Agent Workflow Rules** (for editor/keymap-triggered runs):
   - Inspect target files and related callers before editing; make minimal, strictly scoped diffs.
   - Preserve existing intentional comments/docstrings used as specification or documentation.
   - Run non-interactive checks (tests, lint, typecheck) matching the changed scope and report exact results.
   - Never ask interactive questions or run blocking commands when a check fails or info is missing; report the blocker and stop.

## Constraints

- **No filler**: omit generic coding advice, pleasantries, or restating standard language basics.
- **No guessing**: never invent file paths, symbols, scripts, or commands you did not directly observe.
- **Strict scope**: do not modify any other file in the repository.

## 4. Finish

Reply in 1–2 lines confirming the created file path and its line count.
