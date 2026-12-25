# Effective Dart: Design

## Names
- **DO** use terms consistently across your API and match core library precedents (`toX()`, `asX()`, `pageCount` + `updatePageCount()`).
- **AVOID** abbreviations unless more common than full word (`IOStream`, `HttpRequest`; not `numPages`, `buildRects`).
- **PREFER** most descriptive noun last (`pageCount`, `ChunkedConversionSink`, `CssFontFaceRule`; not `numPages`, `RuleFontFaceCss`).
- **CONSIDER** making call sites read like a sentence (`errors.isEmpty`, `monsters.where((m) => m.hasClaws)`), without awkward filler words (`theCollectionOfErrors`).
- **Non-boolean property/var**: **PREFER** noun phrase (`list.length`, `context.lineWidth`).
- **Boolean property/var**: **PREFER** non-imperative verb phrase (`isEnabled`, `wasShown`, `hasElements`, `canClose`, `shouldConsume`, or unambiguous active verb `closesWindow`; never `empty`, `closeable`, `closingWindow`, `showPopup`).
- **Named boolean parameter**: **CONSIDER** omitting the verb (`paused: false`, `growable: true`, `caseSensitive: false`).
- **Boolean polarity**: **PREFER** positive form (`isConnected`, `hasData`, not `isDisconnected`), unless callers overwhelmingly check the negative form.
- **Side-effect method/function**: **PREFER** imperative verb phrase (`list.add()`, `window.refresh()`).
- **Value-returning method/function**: **PREFER** noun phrase or non-imperative verb phrase when conceptually a parameterized property (`elementAt(3)`, `firstWhere(test)`); **CONSIDER** imperative verb phrase (`downloadData()`, `solveConstraints()`) only when drawing attention to heavy/fallible work.
- **AVOID** starting method/function names with `get`: make it a getter (`breakfastOrder`), drop `get` (`breakfastOrder()`), or pick a specific work verb (`fetch`, `calculate`, `download`).
- **PREFER** `to___()` for snapshot copies (`toSet()`, `toLocal()`) and `as___()` for live views backed by the original (`asMap()`, `asFloat32List()`).
- **AVOID** repeating parameter names in method names (`list.add(element)`, not `addElement`), except to disambiguate (`containsKey` vs `containsValue`).
- **DO** follow mnemonic type parameter conventions: `E` (collection element), `K`/`V` (map key/value), `R` (return type/visitor), `T`/`S`/`U` (single generic & nested non-shadowing), or descriptive names (`Graph<Node, Edge>`).

## Libraries, Classes, Mixins & Constructors
- **PREFER** making declarations private (`_`) unless intentionally public API (narrower contract + analyzer flags unused private dead code).
- **CONSIDER** placing multiple related classes in one library (enables library-private "friend" access without bloating public API).
- **AVOID** single-member abstract classes when a function type works (`typedef Predicate<E> = bool Function(E)`).
- **AVOID** classes with only static members—use top-level functions/vars and library prefixes instead (exception: grouping related constants like `Color.red`).
- **AVOID** extending or implementing external classes not designed for it (breaks on factory changes, `this`-call changes, or added members).
- **DO** use Dart 3 class modifiers (`final`, `interface`, `base`, `sealed`) to enforce whether a class can be extended or implemented outside its library.
- **PREFER** pure `mixin` or pure `class` over `mixin class` in new code.
- **CONSIDER** `const` constructors for immutable value-like classes (note: removing `const` later is a breaking API change).

## Members
- **PREFER** `final` fields and top-level variables (`late final` if needing `this` in declaration initializer).
- **DO** use **getters** when all 5 hold: takes no args & returns a result; caller cares about result over work (O(n) like `.length` is fine, network I/O or exponential work is not); no user-visible side effects (internal caching/logging OK); idempotent (same logical value unless state mutated—not `DateTime.now`); doesn't expose the whole object's state (use `toX()`/`asX()`).
- **DO** use **setters** when taking 1 arg, returning nothing, mutating state, and idempotent.
- **DON'T** define a setter without a corresponding getter (use a method instead; don't add an unwanted getter just to justify a setter).
- **AVOID** runtime `is` checks to fake method overloading when callers statically know the type—define distinct named methods (OK only when callers genuinely hold a supertype and want dynamic dispatch).
- **AVOID** public `late final` fields without initializers (implicitly generates a public setter!). Instead: drop `late`, use a factory constructor, initialize at declaration, or use private `late final _x` + public getter.
- **AVOID** returning nullable `Future?`, `Stream?`, or collection (`List?`)—return empty collection, `Future<T?>`, or empty stream unless `null` carries distinct meaning.
- **AVOID** returning `this` for fluent chaining—Dart has method cascades (`..write('a')..write('b')`).

## Types
Summary: annotate when inference lacks context (even `dynamic`), omit on initialized locals & inferred generic invocations, prefer annotating fields/top-level vars unless obvious.
- **DO** type annotate variables without initializers (locals, fields, top-level).
- **DO** type annotate fields & top-level vars (public and private) unless initializer makes type obvious (literals, constructors, simple arithmetic, well-known factories; still annotate if inferred from another library to avoid silent API drift).
- **DON'T** redundantly annotate initialized local variables (exception: upcasting `Widget result = Text(...);`).
- **DO** annotate return types on non-local functions/methods/getters and parameter types on function declarations (Dart does not infer param types from default values).
- **DON'T** annotate inferred parameter types on anonymous function expressions (`people.map((p) => p.name)`).
- **DON'T** annotate initializing formals or super parameters (`Point(this.x)`, `MyWidget({super.key})`).
- **DO** write type arguments on generic invocations when not inferred (`<String, int>{}`, `StreamController<Event>()`), and **DON'T** write them when inferred (`final Completer<String> r = Completer();`, `Future.value([1, 2])`).
- **AVOID** raw/incomplete generic types (`List` or `Completer<Map>` silently fills `dynamic`/bound—write `List<num>`, `Completer<Map<String, int>>`).
- **DO** explicitly write `dynamic` when inference would fail and `dynamic` is intended (propagating inferred `dynamic` on locals is fine; unused `_` params may omit type).
- **PREFER** full function type signatures (`bool Function(String)` over bare `Function`, except union of multiple arities).
- **DON'T** specify return types on setters (`set foo(Foo v)`) or `operator []=`.
- **DON'T** use legacy typedef syntax (`typedef int Cmp<T>(T a, T b);` — single identifiers silently become `dynamic` param names!); use `typedef Cmp<T> = int Function(T a, T b);`.
- **PREFER** inline function types over typedefs (unless long/frequently reused) and **PREFER** `bool Function(T) predicate` over `bool predicate(T element)` in parameters.
- **AVOID** `dynamic` unless intentionally disabling static checks—prefer `Object?` (any incl. null) or `Object` (any non-null) + `is` checks (except interop with `Map<String, dynamic>`).
- **DO** return `Future<void>` for awaitable async members producing no value (`void` only if callers never await/handle errors).
- **AVOID** returning `FutureOr<T>` (forces callers to branch/always await—use `FutureOr<T>` only in contravariant positions: parameters, or return types of callback parameters):
  ```dart
  // Good: FutureOr<S> is contravariant (callback return inside a parameter).
  Stream<S> asyncMap<T, S>(Iterable<T> items, FutureOr<S> Function(T) cb) async* {
    for (final item in items) {
      yield await cb(item);
    }
  }
  ```

## Parameters
- **AVOID** positional `bool` parameters (use named params, named constructors, or enums; setters are exempt).
- **AVOID** optional positional params if callers may omit earlier ones to pass later ones—use named params instead.
- **AVOID** mandatory params accepting a sentinel "no argument" value (`null`/`''`)—make the param optional.
- **DO** use `[start, end)` (inclusive start, exclusive end) for integer-indexed ranges.

## Equality
- **DO** override `hashCode` whenever overriding `==` (equal objects MUST have equal `hashCode`).
- **DO** ensure `==` is reflexive, symmetric, and transitive.
- **AVOID** custom `==`/`hashCode` on mutable classes (breaks hash-based collections if fields mutate).
- **DON'T** make `==`'s parameter nullable (Dart guarantees `other` is non-null):
  ```dart
  @override
  bool operator ==(Object other) => other is Person && name == other.name;
  ```
