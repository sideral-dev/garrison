# Language Decisions

## Literal Formatting
Use composite literals rather than field-by-field construction.
- **Field names**:
  - **Required** for struct types from other packages (positional order/field set is not part of public API).
  - Optional for package-local small structs (`Type{42}`); still prefer field names for structs with many fields or table tests.
- **Matching braces**: Closing `}` must align at the same indentation as its opening `{`. Never put `}` on the same line as the last value in a multiline literal (use trailing comma + newline).
- **Cuddled braces** (`[]*Type{{ ... }, { ... }}`): permitted for slice/array literals **only** when BOTH brace indentation matches AND all elements are literals or proto builders (never mix a variable like `first` with cuddled `{...}}`):
  ```go
  // Good (cuddled literals with matching brace alignment):
  good := []*Type{{
      Field: "a",
  }, {
      Field: "b",
  }}
  // Bad (mismatched braces / cuddling after a variable):
  bad := []*Type{
      first,
      {
          Field: "b",
      }}
  ```
- **Repeated type names**: Omit redundant element/key types in slice/map literals (`[]*Type{{A: 42}}`, `map[T1]*T2{{A: 1}: {B: 2}}`; `gofmt -s` cleans these). Repeat only for uncommon complex types across distant lines where reminders aid clarity.
- **Zero-value fields**: Omit zero-valued fields in struct literals unless their zero value is essential to understanding the case (e.g., testing `false`/`nil` inputs explicitly in a test table).

## Nil Slices
- Prefer `var s []string` over `s := []string{}` for empty local slices (especially return sources). `len`, `cap`, `range`, and `append` all work identically on `nil` slices.
- Never design APIs that distinguish `nil` slice from empty non-nil slice (`[]T{}`); check emptiness with `len(s) == 0`, not `s == nil`.

## Indentation Confusion, Functions, Conditionals & Loops
Avoid line breaks that align wrapped continuation lines at the same indentation as the body block.
- **Function signatures**: Keep on a single line. To shorten long signatures, refactor (e.g., option struct).
- **Function calls**: Do not break solely for line length; extract locals to shorten calls. Avoid per-arg inline comments (`42, // Port`)—use an option struct or doc comments. Semantic grouping breaks are fine when they clarify structure (e.g., coordinate tuples or `fmt`/`log` args after an unbroken format string). Never split long string literals with `+` just for line length.
- **`if` / `for`**: Keep single-line. Extract booleans (when short-circuiting isn't required) or repeated subexpressions into locals; for `for`, move secondary exit conditions into `if ... { break }`. Multiline closures or struct literals inside `if` initializers are fine if braces match cleanly (`}); err != nil {`).
- **`switch` / `case`**: Keep `case` lists single-line; if excessively long, place `case` alone, indent items, and insert a blank line before the case body:
  ```go
  switch db.TransactionStatus() {
  case
      db.TransactionStarting,
      db.TransactionActive,
      db.TransactionWaiting:

      // body separated by blank line to avoid indentation confusion
  case db.NoTransaction:
      // ...
  }
  ```
- **No Yoda conditions**: `if result == "foo"` (variable on left), never `if "foo" == result`.

## Copying
- Do not copy structs containing non-copyable fields (`sync.Mutex`, `bytes.Buffer` whose internal slice may alias its inline byte array).
- General rule: never copy a value `T` whose methods have pointer receivers `*T`.
- APIs for structs containing non-copyable fields should accept and return `*T` and use pointer receivers (a value receiver silently copies!).

## Don't Panic & `Must` Functions
- Never use `panic` for normal error handling; return `error`.
- In `package main` / startup config errors, prefer `log.Exit` (no stack trace; note `os.Exit` skips `defer`).
- For "impossible" invariant bugs, return an error or call `log.Fatal`.
- **`MustXYZ` / `mustXYZ`**:
  - Production: only for startup/package-level initialization on constant/trusted inputs (`var DefaultVersion = MustParse("1.2.3")`), never on user/request input or where normal error handling works.
  - Tests: helpers calling `t.Helper()` + `t.Fatal` are useful in value contexts like table-test struct fields.

## Goroutine Lifetimes & Synchronous Functions
- Never spawn a goroutine without making clear when/how it exits (blocked goroutines are never GC'd; late sends to closed channels panic; in-flight mutations race).
- Constrain concurrency inside a function (`sync.WaitGroup` + `ctx` cancellation + `wg.Wait()` before returning), or document exit conditions explicitly:
  ```go
  func (w *Worker) Run(ctx context.Context) error {
      var wg sync.WaitGroup
      for item := range w.q {
          wg.Add(1)
          go func() {
              defer wg.Done()
              process(ctx, item) // returns at latest when ctx is canceled
          }()
      }
      wg.Wait() // spawned goroutines never outlive Run
      return nil
  }
  ```
- **Prefer synchronous functions** over asynchronous ones: callers can easily wrap a sync call in `go`, but cannot remove unwanted concurrency. Sync functions localize goroutines and simplify testing.

## Interfaces
- Do not create interfaces until a real need exists (no premature "service"/"repository" abstractions).
- Do not wrap RPC clients in manual interfaces solely for testing—use real transports. Do not add test-only backdoors or export test doubles on production types; place test doubles in dedicated packages (e.g., `spannertest`).
- Keep interfaces minimal, documented (contract, edge cases, errors), and unexported if internal.
- **Consumer defines the interface** (including only methods it uses). Producer exports an interface only when the interface *is* the product/protocol.
- **Accept interfaces, return concrete types** (exceptions: `error`, encapsulation/strategy/factory/command/chaining patterns).

## Generics
- Apply least mechanism: prefer slices, maps, or a unifying interface if sufficient.
- Do not make code generic when only one concrete type is instantiated today—polymorphism is easier to add later than remove.
- Do not invent DSLs (error-handling frameworks, assertion libraries) with generics.
- Good fit: replacing `any` + excessive type switches. Document exported generic APIs with runnable examples.

## Pass Values vs Pointers & Receiver Type
- **Function args**: Do not pass pointers just to save bytes (if a function only reads `*x`, pass `x`). Never pass `*string` or `*io.Reader`. Exceptions: large structs, structs likely to grow, and protobuf messages (always `*pb.Msg` so they satisfy `proto.Message`).
- **Receiver type** (correctness beats micro-optimization; keep all methods on a type consistently pointer or all value):
  - **Must use pointer**: mutates receiver; struct contains non-copyable fields (`sync.Mutex`, `bytes.Buffer`).
  - **Prefer pointer**: large struct/array; struct/array containing pointers to mutable state (signals mutability); when in doubt or future-proofing.
  - **Use value**: slice not resliced/reallocated; map, func, chan; immutable built-in type (`type User string`); small pure-value struct/array with no pointers/mutable fields (`time.Time`); concurrent method that must not see mutations to receiver.
  - Benchmark before choosing value vs pointer for performance.

## `switch` and `break`
- Never write redundant unlabeled `break` at the end of `switch` cases (Go breaks automatically; use comments for intentional empty cases).
- Remember: unlabeled `break` inside a `switch` inside a `for` exits only the `switch`; use a labeled `break loop` to exit the `for`.

## Type Aliases, `%q`, and `any`
- **Type aliases** (`type T1 = T2`): rare, primarily for package migrations. Use type definitions (`type T1 T2`) for new types.
- **Use `%q`** instead of `\"%s\"` or `'%s'` in human-facing format strings—makes empty strings (`""`) and control chars obvious.
- **Use `any`** instead of `interface{}` in new code.
