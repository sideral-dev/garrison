# Effective Dart: Documentation

## Comments
- **DO** format all comments (doc, inline, TODOs, even fragments) like sentences: capitalize first word (unless case-sensitive identifier) and end with `.` (or `!`/`?`).
- **DON'T** use block comments (`/* ... */`) for documentation—reserve `/* */` only for temporarily commenting out code; use `//` everywhere else.

## Doc Comments
- **DO** use `///` (not `/** ... */` JavaDoc style or `//`) for members and types.
- **PREFER** doc comments for public APIs.
- **CONSIDER** library-level doc comments (placed before `library;` and any metadata annotations: summary, terminology, walkthrough samples, key symbol links, external refs).
- **CONSIDER** doc comments for private APIs used across the library.
- **DO** start with a brief, user-centric single-sentence summary ending with `.`.
- **DO** separate the first sentence into its own paragraph (blank `///` line before details—`dart doc` uses the first paragraph as the summary).
- **AVOID** redundancy with surrounding context (don't restate class name, parameter types, or signature).
- **Phrasing by declaration kind**:
  - **PREFER** third-person verb for functions/methods whose primary purpose is a side effect (`/// Deletes the file at [path].`, `/// Starts the stopwatch...`).
  - **PREFER** noun phrase for non-boolean properties/variables (`/// The number of checked buttons...`, even for computed getters).
  - **PREFER** `"Whether ..."` + noun/gerund phrase for boolean properties/variables (`/// Whether the modal is visible.` — omit `"or not"`).
  - **PREFER** noun phrase or `"Whether ..."` for functions/methods whose primary purpose is returning a value (`/// The [index]th element...`, `/// Whether this iterable contains [element].` — even if method name is a verb like `take()`).
  - **PREFER** noun phrase describing an *instance* for libraries and types (`/// A chunk of non-breaking output text...`).
- **DON'T** document both getter and setter of a property—document only one (`dart doc` merges them and discards the setter's doc).
- **CONSIDER** code samples:
  - Dart >=3.13: prefer external tested/formatted files in `example/` or `test/` embedded with `{@example /example/file.dart#region}` using `// #region`, `// #endregion`, `// #hide`:
    ```dart
    // example/hello_world.dart
    // #region main
    final message = greet('Dash');
    assert(message == 'Hello, Dash!'); // #hide
    // #endregion

    // lib/greeter.dart
    /// A greeting message for [name].
    ///
    /// {@example /example/hello_world.dart#main}
    String greet(String name) => 'Hello, $name!';
    ```
  - Inline fenced blocks (` ```dart `) work well for tiny illustrative snippets, pseudocode, ASCII diagrams, or non-Dart code.
- **DO** wrap in-scope identifiers in square brackets (`[StateError]`, `[anotherMethod]`, `[Duration.inDays]`, `[Point.new]`, `[Point.polar]`) without parens/args.
- **DO** explain parameters, return values, and exceptions in prose (never `@param`/`@returns`/`@throws`); consider paragraphs starting with `"The [param]..."`, `"Returns..."`, `"Throws..."`.
- **DO** put doc comments **before** metadata annotations (`/// Doc.` above `@override`/`@Component(...)`).

## Markdown & Writing
- **AVOID** excessive Markdown and **AVOID** HTML formatting (except rare complex tables).
- **PREFER** triple-backtick fences (`` ```dart ``) over 4-space indentation for code blocks.
- **PREFER** brevity (clear, precise, terse).
- **AVOID** non-obvious abbreviations/acronyms (even `i.e.`, `e.g.`, `et al.`).
- **PREFER** `"this <noun>"` (not `"the"` or bare `"this"`) to refer to the receiver instance (`/// Whether this box contains a value.`).
