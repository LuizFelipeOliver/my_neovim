<!-- mode: edit -->

# ClickUp Task Breakdown to `.notes/notes.org`

- **Input**: Extract the ClickUp task URL or ID from the user prompt (ignore the current buffer/line reference unless relevant). If no ClickUp URL/ID was provided, stop and reply with a 1-line blocker.
- **Fetch via MCP**: Use the ClickUp MCP tools to read the task's title, description, status, priority, comments, checklist/subtasks, and linked items. If the ClickUp MCP is unavailable or the task cannot be fetched, stop immediately and report the exact blocker in 1 line — never guess or invent task requirements.
- **Codebase Check**: Read `AGENTS.md` (if present) and inspect only the relevant files in the repository to map where changes belong, existing patterns to follow, and potential gotchas.
- **Write `.notes/notes.org` (ONLY)**:
  - Target file: `.notes/notes.org` at the repository root (create `.notes/` and initialize with `* Notes` if missing).
  - Never modify any source code file — edit **only** `.notes/notes.org`.
  - If a heading with the same `:CLICKUP_URL:` or task ID already exists in `.notes/notes.org`, update that entry in place; otherwise append under `* Notes` (or at the end of the file).
  - Write the note in **PT-BR** (keeping real file paths, symbols, and technical terms in English) using Org-mode structure:
    ```org
    * TODO [<task-id>] <título da task>
      :PROPERTIES:
      :CLICKUP_URL: <url>
      :END:
    ** Resumo
      <2-4 linhas explicando o objetivo e contexto>
    ** O que fazer
      - [ ] <passo concreto citando o arquivo/módulo exato>
    ** Critérios de aceite
      - [ ] <critério verificável>
    ** Pontos de atenção / Dúvidas
      - <riscos, gotchas do AGENTS.md ou lacunas na descrição>
    ```
- **Constraints**: Never ask interactive questions; never invent file paths or symbols not verified in the repo.
