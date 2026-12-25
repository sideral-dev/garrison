# Testing Best Practices

## Leave Testing to the `Test` Function
Distinguish:
- **Test helpers**: setup/cleanup functions; failures are environment failures (call `t.Helper()` + `t.Fatal`).
- **Assertion helpers**: functions checking SUT correctness and failing `t` (unidiomatic—avoid).

When validation repeats across tests:
1. Inline validation + failure in `Test*` (simple cases).
2. Unify similar cases into a table-driven test with validation inlined in the loop.
3. For complex/multi-caller validation, write a helper returning a value, `error`, or `cmp.Option` (`cmp.Transformer`, `cmpopts.*`)—let `Test*` decide whether/how to fail with full callsite context:
   ```go
   func polygonCmp() cmp.Option {
       return cmp.Options{
           cmp.Transformer("polygon", func(p *s2.Polygon) []*s2.Loop { return p.Loops() }),
           cmpopts.EquateApprox(1e-8, 0),
       }
   }
   // Inside Test*:
   if diff := cmp.Diff(want, got, polygonCmp()); diff != "" {
       t.Errorf("Fencepost(place, 1m) diff (-want +got):\n%s", diff)
   }
   ```

## Extensible Validation APIs (Acceptance Testing)
When users implement your library's interface (like `io/fs.FS` -> `testing/fstest.TestFS`), provide black-box contract validation:
1. Create a `<pkg>test` package (e.g., `chesstest`).
2. Export `Exercise<Type>(...) error` accepting the user's implementation.
3. Choose failure reporting discipline:
   - **Fail fast**: return sentinel/custom error on first invariant violation (simple, fast suites).
   - **Aggregate all failures**: collect violations into an aggregating custom error type (best for slow suites, matches "keep going").
4. Reserve `t.Fatal` (with `t.Helper()` and `t.Cleanup`) strictly for test-infrastructure setup failures, never for assertion shortcuts. Callers check the returned `error` in their own `Test*` function.

## Use Real Transports
For HTTP/RPC integration tests, connect the **real production client** over the real transport to a test-double server (mock/stub/fake `OperationsServer`), rather than hand-mocking the client interface. Prefer testing libraries provided by the service's authors.

## `t.Error` vs `t.Fatal` & Helper Error Handling
- Use `t.Fatal` for setup preconditions without which the test cannot run (in helpers or before a table loop).
- Inside a table test for a single-row blocker:
  - Without subtests: `t.Error(...)` + `continue`.
  - Inside `t.Run`: `t.Fatal(...)` (aborts only that subtest).
- **Test setup helpers**: call `t.Helper()` + `t.Fatalf("Setup failed: ...: %v", err)` directly rather than returning `error` to clutter every test; register teardown with `t.Cleanup(...)`. If a helper can never fail, remove `t *testing.T` from its parameters.

## Never Call `t.Fatal` from Separate Goroutines
`t.FailNow`/`t.Fatal`/`t.Fatalf` must **only** be called on the goroutine running the `Test` or `t.Run` subtest (`t.Parallel()` does not change this—it's still the test's own goroutine). Inside spawned goroutines, call `t.Errorf(...)` and `return`.

## Field Names in Table Struct Literals
Prefer explicit field names in table-driven test structs when cases span >20–30 lines, adjacent fields share a type, or you want to omit zero-valued fields.

## Scope Setup to Specific Tests
Call setup helpers explicitly inside only the tests that need them—**never** run expensive/fallible setup in `func init()` (penalizes running isolated tests via `go test -run`).
- **Amortizing expensive setup (`sync.Once`)**: appropriate when setup is expensive, needed by only *some* tests, and requires **no teardown** (caveat: `sync.Once` does not easily respect per-caller context cancellation if two callers race):
  ```go
  var dataset struct {
      once sync.Once
      data []byte
      err  error
  }
  func mustLoadDataset(t *testing.T) []byte {
      t.Helper()
      dataset.once.Do(func() { dataset.data, dataset.err = os.ReadFile("testdata/dataset") })
      if dataset.err != nil {
          t.Fatalf("Could not load dataset: %v", dataset.err)
      }
      return dataset.data
  }
  ```
- **Custom `TestMain(m *testing.M)`**: last resort—only when **all** tests in the package need shared expensive setup **with teardown** (typically functional tests; extract unrelated tests first). Delegate to a `runMain(ctx, m) (int, error)` helper so `defer`s run before `os.Exit(code)` in `TestMain`. Tests must remain hermetic (reset any modified shared state):
  ```go
  func runMain(ctx context.Context, m *testing.M) (int, error) {
      d, err := setupDatabase(ctx)
      if err != nil {
          return 0, err
      }
      defer d.Close() // runs after m.Run(), before os.Exit
      db = d
      return m.Run(), nil
  }
  func TestMain(m *testing.M) {
      code, err := runMain(context.Background(), m)
      if err != nil {
          log.Fatal(err)
      }
      os.Exit(code)
  }
  ```
