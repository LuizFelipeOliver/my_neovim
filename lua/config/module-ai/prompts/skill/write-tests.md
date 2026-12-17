<!-- mode: edit -->

# Write Standardized Tests

- **Scope**: Read only the listed file/ranges (`@test` targets, visual selection, or enclosing scope). Do not modify production logic unless explicitly asked.
- **Framework & Layout**: Detect the repository's existing test framework, directory layout, naming convention, and assertion style from manifests and existing tests; if none exist, use the language's standard test runner.
- **Structure**: Follow Arrange / Act / Assert (AAA). Keep each test focused on one behavior with a clear, behavior-oriented name.
- **Coverage**: Cover every scenario noted in `@test` comments, plus happy path, boundary/edge cases, and error paths for the target unit.
- **Isolation**: Test public behavior/contracts rather than internal implementation details. Prefer real inputs and lightweight fakes over mocks; mock only external I/O (network, filesystem, clock, third-party services).
- **Cleanup & Verify**: Remove resolved `@test` comments from the source file after writing the tests. Run the targeted test command for the new/updated test file to verify it passes; never ask questions.
