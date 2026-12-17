<!--
help do create the instrution do generate de code usign the base a pseudocode
the idea is the I write in the file a example of the int the file itsel and them generate the code using the instrution in comments and tranform in a documentation,
is need to use the doc type like @param @type
the code need to be generate using kind the best feature os the language, using sintaxe sugar when possible and respect the contract generate
-->

# Implement from Pseudocode & Tags

- **Scope**: Read only the listed file/ranges (with ~15 lines context). Skip `git diff` if ranges or `@ai`/`@err` targets were provided; otherwise inspect `git diff -- <file>` (or whole file if untracked).
- **Implement**: Turn inline examples, skeletons, comments, and `@ai`/`@err` tags in scope into minimal, idiomatic code using the language's best features/syntactic sugar while strictly honoring the contract (types, args, returns, constraints).
- **Docs**: Convert instruction comments and resolved `@ai`/`@err` tags into native doc annotations (`@param`, `@type`, `@return`), keeping useful constraints and removing prompt phrasing.
- **Constraints**: Edit only the listed target file(s); never invent unverified APIs; run a fast non-interactive check if available; never ask questions.
