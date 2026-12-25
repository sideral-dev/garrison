# Effective Dart: Usage

## Libraries (`import` and `export`)
- **DO** use URI strings in `part of` directives (`part of '../../my_library.dart';`, never `part of my_library;`).
- **DON'T** import libraries inside another package's `lib/src/` (private implementation, can break on minor releases).
- **DON'T** let an import path reach into or out of `lib/` (no `/lib/` in paths, no `../` escaping `lib/`). Importing `lib/` from `test/` or `bin/` MUST use `package:` imports (relative + `package:` to the same file creates two distinct libraries in Dart!).
- **PREFER** relative imports for files on the same side of `lib/` (within `lib/` or within `test/`).

## Null
- **DON'T** explicitly initialize nullable variables (`Item? bestItem;`, not `= null`) or optional nullable parameter defaults (`[String? msg]`, not `= null`).
- **DON'T** compare booleans to `true`/`false`:
  - Non-nullable: `if (flag)` / `if (!flag)`.
  - Nullable `bool?`: use `if (flag ?? false)` (makes null handling obvious) or `if (flag != null && flag)` (when you need type promotion inside the `if` body).
- **AVOID** `late` if you need to check whether it was initialized—use a nullable non-`late` variable instead (unless `null` is a valid initialized value, where a separate boolean is justified).
- **CONSIDER** type promotion (works on locals, params, and private `final` fields) or workarounds for public/mutable fields instead of repeated `!`:
  ```dart
  // Null-check pattern (binds non-nullable local):
  if (this.response case var response?) {
    return '${response.url}: ${response.reason}';
  }
  // Or explicit final local copy (watch for stale values / writing back):
  final response = this.response;
  if (response != null) return '${response.url}: ${response.reason}';
  ```

## Strings
- **DO** use adjacent string literals to concatenate literals across lines (no `+`).
- **PREFER** string interpolation (`'Hello, $name! ${year - birth}'`) over `+` chains (`.toString()` alone is fine for a single object).
- **AVOID** unnecessary `{}` in interpolation (`'$name'`, keep `${decade}s` when followed by alphanumeric).

## Collections
- **DO** use collection literals (`<Point>[]`, `<String, Address>{}`, `<int>{}`) over unnamed `Map()`/`Set()`, and leverage `...`, `...?`, collection `if`, and collection `for` (named constructors like `List.from`, `Map.fromIterable` remain valid):
  ```dart
  var arguments = [
    ...options,
    command,
    ...?modeFlags,
    for (var path in filePaths)
      if (path.endsWith('.dart')) path.replaceAll('.dart', '.js'),
  ];
  ```
- **DON'T** check `.length == 0` or `!.isEmpty`—use `.isEmpty` / `.isNotEmpty` (some `Iterable`s compute `.length` in O(n)).
- **AVOID** `Iterable.forEach()` with a function literal—use `for (final x in xs)`. Exceptions: passing an existing function tear-off (`people.forEach(print)`) or `Map.forEach()`.
- **DON'T** use `List.from(iterable)` unless changing element type (`List<int>.from(nums)`); use `iterable.toList()` to preserve the original generic type (`List.from` returns `List<dynamic>`).
- **DO** use `iterable.whereType<T>()` instead of `.where((e) => e is T)` or `.where(...).cast<T>()`.
- **DON'T** use `.cast<T>()` when a nearby operation handles it (`List<int>.from(stuff)` instead of `stuff.toList().cast<int>()`; `stuff.map<double>(...)` instead of `.map(...).cast<double>()`).
- **AVOID** `.cast<T>()` generally (creates a lazy wrapper checking types on every access): prefer creating with the right type upfront, casting elements on access (`(n as int)`), or eager `List<T>.from(...)` when accessing most elements.

## Functions & Variables
- **DO** use local function declarations (`void localFn() {}`) instead of binding lambdas to variables (`var localFn = () {};`).
- **DON'T** write a lambda when a tear-off works (`print`, `buffer.write`, `String.fromCharCode`, `StringBuffer.new`).
- **DO** follow one consistent rule for locals across the codebase: either `final` for non-reassigned + `var` for reassigned, OR `var` for all locals (keep `final` on fields/top-level vars either way).
- **AVOID** storing derived values you can calculate in getters (avoids stale cache bugs and memory waste; only cache after proving a perf issue, with a comment).

## Members & Constructors
- **DON'T** wrap a field in trivial getters/setters (Dart fields and getters/setters are ABI/source-interchangeable).
- **PREFER** a `final` field for read-only properties (use private field + public getter only if mutated internally after construction).
- **CONSIDER** `=>` for simple single-expression members (including simple paired setters); use `{ ... }` for multiline or nested conditionals/cascades.
- **DON'T** use `this.` except to avoid local/param shadowing or to redirect to a named constructor (`: this.black()`). Note: constructor params do not shadow fields in initializer lists.
- **DO** initialize fields at their declaration when independent of constructor params (`late` allows referencing `this` in declaration initializers).
- **DO** use initializing formals (`Point(this.x, this.y);`) when parameter names match fields.
- **DON'T** use `late` when a constructor initializer list can initialize non-nullable fields (preserves static safety and performance).
- **DO** use `;` instead of `{}` for empty constructor bodies.
- **PREFER** concise constructor syntax (Dart >=3.13) for declarations—use `new`/`factory` instead of repeating the class name:
  ```dart
  class Logger {
    final String name;
    factory(String name) => _cache[name] ??= Logger._internal(name);
    new _internal(this.name);
    new fromJson(Map<String, Object?> json) : name = json['name'] as String;
  }
  ```
- **DON'T** use `new` when invoking constructors.
- **DON'T** write redundant `const` inside already-constant contexts (const collection literal, const constructor call, metadata annotation, const var initializer, switch `case` expression — note: optional parameter default values are *not* implicitly const).

## Error Handling
- **AVOID** `catch` without an `on` clause (swallows `AssertionError`, `ArgumentError`, `StackOverflowError`, `OutOfMemoryError`). Even framework catch-alls should prefer `on Exception`.
- **DON'T** silently discard caught errors from bare `catch` (log, display, or rethrow).
- **DO** throw `Error` (and subclasses like `ArgumentError`, `StateError`) **only** for programmatic bugs; throw `Exception` (or custom non-`Error` types) for runtime failures.
- **DON'T** explicitly catch `Error` or its subclasses—let bugs surface and fix the root cause.
- **DO** use `rethrow;` (not `throw e;`) to preserve the original stack trace.

## Asynchrony
- **PREFER** `async`/`await` over raw `.then()`/`.onError()` chains.
- **DON'T** mark a function `async` when it has no effect (e.g., directly returning a `Future`). Keep `async` only when using `await`, throwing an async error, or implicitly wrapping a sync return value in a `Future`.
- **CONSIDER** higher-order `Stream` methods (`map`, `where`, etc.) to transform streams (handles errors and closing properly).
- **AVOID** `Completer` directly (reserve for low-level async primitives or bridging non-Future callback APIs).
- **DO** check `if (value is Future<T>)` (never `if (value is T)`) when disambiguating `FutureOr<T>` where `T` could be `Object` (since `Future<Object>` implements `Object`, `is T` misclassifies a `Future` as a sync value):
  ```dart
  Future<T> logValue<T>(FutureOr<T> value) async {
    if (value is Future<T>) {
      var result = await value;
      print(result);
      return result;
    }
    print(value);
    return value;
  }
  ```
