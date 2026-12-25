---
name: effective-dart
description: Official Effective Dart guidelines covering Style, Documentation, Usage, and Design for Dart and Flutter code. Use when writing, reviewing, documenting, or refactoring Dart libraries, classes, APIs, async code, collections, or comments.
metadata:
  source: https://dart.dev/effective-dart
---

# Effective Dart

Two overarching themes: **Be consistent** (code that looks different should differ meaningfully) and **Be brief** (economical, not code-golfed).

## Rule Strengths
- **DO / DON'T**: Always follow / almost never deviate.
- **PREFER / AVOID**: Follow unless you understand the full implications of an exception.
- **CONSIDER**: Optional depending on context and local precedent.

## Always-Apply Baseline Rules

- **Casing**: `UpperCamelCase` for types/extensions/type params; `lowerCamelCase` for members/variables/params/constants/enums; `lowercase_with_underscores` for packages/dirs/files/import prefixes. Acronyms >2 letters capitalize like words (`HttpRequest`, `Uri`); 2-letter acronyms stay uppercase if uppercase in English (`ID`, `UI`, `TV`, else `Mr`, `St`); all lowercase at start of `lowerCamelCase` (`httpConnection`, `tvSet`). Never use leading `_` on non-private locals/params or Hungarian prefixes (`kFoo`). Don't explicitly name `library;`.
- **Directives & Formatting**: Order sections alphabetically with blank lines: `dart:` imports, `package:` imports, relative imports, `export`s. Format with `dart format`, prefer <=80 chars, use `{}` on all flow control (exception: single-line `if` without `else`).
- **Comments**: Format all comments as capitalized, punctuated sentences using `//` (never `/* */` for docs). Use `///` for doc comments (before metadata annotations), starting with a single-sentence summary paragraph, `[identifier]` links, and prose (no `@param`/`@returns`).
- **Idiomatic Usage**: Never init vars/defaults to `null` or compare booleans to `true`/`false` (use `?? false` or `!= null &&` for `bool?`). Use adjacent strings, interpolation (`$x`, omit `{}` when unneeded), collection literals, `.isEmpty`/`.isNotEmpty`, `whereType<T>()`, tear-offs, initializing formals (`this.x`), `;` for empty constructors, no `new` on invocations, no redundant `const`, `rethrow`, `async`/`await`.
- **API Design**: Prefer private & `final`; use class modifiers (`final`, `interface`, `base`, `sealed`) and pure `mixin`/`class`. Don't wrap fields in trivial getters/setters; use getters for field-like access (no `get` prefix). Annotate non-local signatures and uninitialized vars; omit redundant local types, inferred generic args, closure param types, and initializing formal types. Prefer `Object`/`Object?` over `dynamic`, `Future<void>` over `Future`, avoid positional `bool` params and returning `FutureOr<T>` or `this`. Override `hashCode` with `==` (non-nullable `Object other`).

## Progressive Reference Routing

Load only the guide matching your current task:

| When working on... | Read |
|---|---|
| Naming/casing, acronyms, wildcards, library directives, import/export ordering, or formatting | `references/style.md` |
| Inline comments, `///` doc comments, phrasing rules, `{@example}`, `[references]`, or Markdown in docs | `references/documentation.md` |
| `part of`/imports, null safety/`late`/patterns, strings, collections/`cast`, functions/tear-offs, members, constructors, error handling, or `async`/`Stream`/`Completer`/`FutureOr` | `references/usage.md` |
| API naming (`to`/`as`, bools, type params), libraries, classes/mixins/modifiers, getters/setters, type inference & function types, parameters, or `==`/`hashCode` | `references/design.md` |
