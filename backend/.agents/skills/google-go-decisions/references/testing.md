# Testing Decisions

## Core Principle: Useful Test Failures
Failures must be diagnosable without reading test source. Every failure message must report:
1. What failed (function name, even if seemingly obvious from `TestFoo`)
2. Inputs (or descriptive case name if inputs are large/opaque)
3. Actual result (`got`)
4. Expected result (`want`)

Standard format: `YourFunc(%v) = %v, want %v` (always **got before want**; prefer words `got`/`want` over `actual`/`expected`).

## Testing Framework & Assertion Libraries
- Use **only** stdlib `testing` (no 3P test frameworks, no assertion libraries).
- Assertion libraries hide failure context, fragment output conventions, and often stop early via `t.Fatal`.
- For domain-specific comparison helpers, return a value or `error` to the test instead of passing `*testing.T` to assert inside the helper.

## Comparisons, Diffs & Stability
- **Full structures**: Build expected struct/slice/map and compare wholesale with `cmp.Equal` / `cmp.Diff` instead of field-by-field checks (unless irrelevant fields obscure intent—use `cmpopts` like `cmpopts.IgnoreInterfaces`, or `protocmp.Transform()` for protos). Multiple return values do not need wrapping in a struct; check individually.
- **Avoid `reflect.DeepEqual`** (brittle on unexported fields/internals) and avoid `pretty` in new code (ignores `nil` vs empty slice, interface types, compares unexported fields, unsafe for protos).
- **Never use `cmp` in production** (it intentionally panics on suspect comparisons).
- **Compare stable semantic results**, not unstable serialized output (e.g., unmarshal JSON and compare data rather than comparing raw `json.Marshal` bytes).
- **Print diffs** for large values with a leading newline and explicit direction key matching argument order:
  ```go
  if diff := cmp.Diff(want, got); diff != "" {
      t.Errorf("Foo(%v) returned unexpected diff (-want +got):\n%s", in, diff)
  }
  ```
  (If calling `cmp.Diff(got, want)`, write `(-got +want)`.)
- Formatting tips: `%q` for strings, `%+v` for small structs, `cmp.Diff` for large values. For multi-call tests, identify which call failed and relevant state. Setup failures need less detail (`t.Fatalf("Setup: ...: %v", err)`).

## Keep Going (`t.Error` vs `t.Fatal`)
- Prefer `t.Error` so all mismatches surface in one test run.
- Use `t.Fatal` only when subsequent checks would be meaningless/misleading (e.g., setup failure, unexpected error before checking output, failed encode before decode).
- In table-driven tests with subtests, `t.Fatal` inside `t.Run` stops only that subtest (cleaner than `t.Error` + `continue`).

## Test Error Semantics
- Do **not** compare exact error strings to check error types (creates brittle change-detector tests). String checks are only okay to verify properties of *your own* package's message (e.g., includes parameter name).
- Check presence (`gotErr := err != nil; gotErr != tc.wantErr`) when only pass/fail matters—don't use `cmpopts.EquateErrors` + `cmpopts.AnyError` when a `bool` suffices.
- Check semantic error identity with `errors.Is` or `cmp.Equal(got, want, cmpopts.EquateErrors())`.

## Subtests (`t.Run`)
- Use when you need filtering, per-case cleanup, or parallelism (especially table-driven tests). Do not wrap single-input tests in subtests.
- Subtests must be **independent** (runnable individually via `-run`). Never use sequential stateful `t.Run` blocks ("Provision", "Do", "Teardown") for one scenario—keep them flat in one test function with clear per-step failure messages.
- Unrelated cases -> separate `Test*` functions (use helper or `sync.Once` for shared expensive setup; `t.Run` + `t.Cleanup` is okay when shared cleanup is needed).
- **Subtest names**: concise, identifier-like, easy to type in `-run`. Avoid spaces (turned into `_`), non-printing chars, and **never use `/`** (breaks subtest filter splitting). Put long explanations in a separate `desc` field printed on failure; still include inputs in failure messages.

## Table-Driven Tests
- Use when many inputs share identical verification logic or invariants.
- **Avoid data-driven traps**: if rows need conditional branches/switches for different setup or checking logic, split into separate test functions (e.g., `TestDivide` + `TestDivideErrors`, or `TestDecode` + `TestDecodeWithFake`) sharing helpers rather than packing branching flags into one table.
- **Never identify failing rows by loop index (`case #%d`)**: print inputs and/or descriptive case name.
  ```go
  func TestTranslate(t *testing.T) {
      tests := []struct {
          name, desc, src, want string
      }{
          {name: "empty_input", desc: "regression #1234", src: "", want: ""},
      }
      for _, tc := range tests {
          t.Run(tc.name, func(t *testing.T) {
              got := Translate(tc.src)
              if got != tc.want {
                  t.Errorf("%s\nTranslate(%q) = %q, want %q", tc.desc, tc.src, got, tc.want)
              }
          })
      }
  }
  ```

## Test Helpers
- Perform setup/cleanup (failures = environment failures, not SUT assertion failures).
- Parameter order: `(ctx context.Context, t *testing.T, ...)` — call `t.Helper()` first so failures report caller's line:
  ```go
  func readTestFile(ctx context.Context, t *testing.T, path string) string {
      t.Helper()
      b, err := readFile(ctx, path)
      if err != nil {
          t.Fatalf("Setup: readFile(%q): %v", path, err)
      }
      return string(b)
  }
  ```
- Do not abuse `t.Helper()` to build assertion helpers.

## Test Packages
- **Same package (`package foo` in `foo_test.go`)**: white-box access to unexported symbols; note runnable `Example`s won't show `foo.` qualifier.
- **External package (`package foo_test`)**: black-box testing of exported API, breaking circular test-helper dependencies, standalone integration tests, and runnable `Example`s.
