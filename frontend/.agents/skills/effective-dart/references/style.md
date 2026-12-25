# Effective Dart: Style

## Identifiers
- **DO** name types (`class`, `enum`, `typedef`, type params, annotation classes) `UpperCamelCase` (`SliderMenu`, `HttpRequest`). For zero-arg annotation classes, you may also define a `lowerCamelCase` constant (`const foo = Foo(); @foo`).
- **DO** name extensions `UpperCamelCase` (`extension MyFancyList<T> on List<T>`).
- **DO** name packages, directories, and source files `lowercase_with_underscores` (`file_system.dart`, not `file-system.dart` or `SliderMenu.dart`).
- **DO** name import prefixes `lowercase_with_underscores` (`import 'dart:math' as math;`, `as angular_components`).
- **DO** name other identifiers (members, top-level defs, vars, params, named params) `lowerCamelCase`.
- **PREFER** `lowerCamelCase` for constants and enum values (`const defaultTimeout = 1000`). Exceptions for `SCREAMING_CAPS`: matching existing code in a file/library, or Java-parallel generated code (e.g., protobuf enums).
- **DO** capitalize acronyms/abbreviations >2 letters like words (`Http`, `Uri`, `Nasa`, `HttpsFtp`/`HttpSftp`).
  - 2-letter exception: keep ALL CAPS only if both letters are capitalized in English (`ID`, `TV`, `UI`); otherwise capitalize like a word (`Mr`, `St`, `Rd`).
  - At the start of a `lowerCamelCase` identifier, keep the whole abbreviation lowercase (`httpConnection`, `tvSet`, `mrRogers`).
- **PREFER** wildcards (`_`) for unused parameters of *anonymous local* callbacks (Dart >=3.7 allows multiple non-binding `_`; earlier versions use `_`, `__`). Top-level/method declarations must keep descriptive parameter names:
  ```dart
  futureOfVoid.then((_) => print('Done.'));
  future.onError((_, _) => print('Failed.')); // Dart >=3.7
  ```
- **DON'T** use leading `_` on non-private identifiers (locals, params, local functions, library prefixes)—leading `_` signals library-private declarations only.
- **DON'T** use prefix letters / Hungarian notation (`defaultTimeout`, never `kDefaultTimeout`).
- **DON'T** explicitly name libraries (`library;`, never `library my_library;`; Dart derives unique URIs from path).

## Ordering (`directives_ordering`)
Separate each section with a blank line; **DO** sort every section alphabetically:
1. `dart:` imports
2. `package:` imports
3. Relative imports
4. `export`s (in a separate section after all imports)

## Formatting
- **DO** format with `dart format` (official whitespace rules = `dart format` output).
- **CONSIDER** refactoring code (shorter locals, hoisting subexpressions) if `dart format` output is still hard to read.
- **PREFER** lines <=80 characters (excess length usually signals overly verbose names; `dart format` does not split string literals automatically).
  - Exceptions: URIs/file paths in comments or strings (keep searchable); multiline strings where newlines are significant.
- **DO** use curly braces `{}` for all flow control statements (prevents dangling `else`).
  - Exception: single-line `if` with no `else` (`if (arg == null) return defaultValue;`). Always use `{}` if the body wraps to the next line.
