# Error Handling & Documentation

## Error Handling

### Error Structure
- If callers (or tests) must distinguish error conditions programmatically, give errors structure—never match `.Error()` strings with regex/substring.
- **Sentinels** (`var ErrDuplicate = errors.New("duplicate")`): check with `==` or `errors.Is` (prefer `errors.Is` when wrapping is possible).
- **Structured types** (e.g., `os.PathError`, or gRPC `status` with canonical `codes`): expose fields/codes callers need programmatically; check with `errors.As` / `status.Code`.
- Orchestrating related concurrent ops where only the first error matters: consider `golang.org/x/sync/errgroup`.

### Adding Information (`%v` vs `%w`)
- Omit info the inner error already provides (e.g., `os.Open` already includes the filename -> `fmt.Errorf("load launch code settings: %v", err)`, NOT `"could not open settings.txt: %v"`).
- Never wrap without adding context (`fmt.Errorf("failed: %v", err)` -> just `return err`).
- Omit stop words (`failed to`, `couldn't`, `unable to`) to prevent `failed to X: failed to Y: ...`. Encode the specific action that failed when a function has multiple steps (`load certificate`, `verify signature from %s`, `apply certificate from %s`).
- **`%v` (drop structure / new error)**:
  - Adding human-readable context when callers shouldn't inspect inner error (`errors.Is`/`errors.As`).
  - System boundaries (RPC, IPC, storage): translate internal errors into canonical error space (e.g., gRPC `codes.Internal`/`NotFound`/`PermissionDenied`) instead of leaking raw internal errors.
- **`%w` (wrap for programmatic inspection)**:
  - Internal helpers adding context while preserving underlying sentinel/type for `errors.Is`/`errors.As`.
  - Exported APIs *only* when the wrapped underlying error is explicitly documented and tested as part of the API contract.

### Placement of `%w`
- **Default: place `%w` at the end** (`fmt.Errorf("context: %w", err)`) so printed text matches `Unwrap()` chain order (newest -> oldest: `err3: err2: err1`). Never bury `%w` in the middle.
- **Exception — sentinel categorization**: place sentinel `%w` at the **start** so error category appears first:
  ```go
  var ErrParseInvalidHeader = fmt.Errorf("%w: invalid header", ErrParse)
  return fmt.Errorf("%w: invalid character in header: %v", ErrParseInvalidHeader, err)
  ```

### Logging Errors & `log.V`
- Include diagnostic context; never log PII to inappropriate sinks.
- **Don't both log and return**: let the caller decide to log, rate-limit (`rate.Sometimes`), recover, or exit.
- Use `log.Error` sparingly (flushes, expensive); reserve for *actionable* errors, not merely "serious" warnings. Use monitoring/metrics (like `expvar`) for alerting.
- **`log.V` verbosity**: establish levels (e.g., `V(1)` brief, `V(2)` trace, `V(3)` state dumps). Guard expensive argument evaluation so it doesn't run when disabled:
  ```go
  if log.V(2) {
      log.Infof("Handling %v", sql.Explain()) // Bad: log.V(2).Infof(..., sql.Explain())
  }
  ```

### Startup, Panics & Recover
- **Program init errors** (bad flags/config): propagate to `main` and call `log.Exit` with actionable fix instructions (not `log.Fatal`, which adds an unhelpful stack trace).
- **Unrecoverable broken invariants**: use `log.Fatal` rather than `panic` (`panic` runs `defer`s which can deadlock or corrupt state). Do **not** recover arbitrary panics in servers (propagates corrupted state; `net/http`'s recovery is considered a historical mistake).
- **Acceptable panics**:
  1. API misuse / invariant violation in libraries without leveled `log` (like `reflect`).
  2. Internal-only unwinding (e.g., recursive parser) with a matching `defer recover()` at the package boundary that **only catches its own unexported sentinel/type** and re-panics anything else (`panic(p)`), while carefully managing resources in `defer`:
     ```go
     type syntaxError struct{ msg string }

     func Parse(in string) (_ *Node, err error) {
         defer func() {
             if p := recover(); p != nil {
                 sErr, ok := p.(*syntaxError)
                 if !ok {
                     panic(p) // re-panic anything outside our package's domain
                 }
                 err = fmt.Errorf("syntax error: %v", sErr.msg)
             }
         }()
         // ... internal helpers may panic(&syntaxError{...})
     }
     ```
  3. Unreachable code marker after `log.Fatalf(...)`: `panic("unreachable")`.
  4. Fatal failure in `init()` or `Must*` before flags are parsed (never call `glog` before flag parsing).

## Documentation

### What to Document (Skip Obvious Defaults)
- **Params/fields/options**: Don't mechanically list every param; document non-obvious, error-prone, or behavior-changing ones.
- **Contexts**: Do **not** restate that cancellation interrupts and returns `ctx.Err()`. **Do** document exceptions: non-`ctx.Err()` return on cancel, other stop mechanisms (`Stop()`), async cancellation, or special requirements (no deadline, required context value — though avoid designing APIs with such demands).
- **Concurrency**: Implied defaults — read-only ops are concurrent-safe; mutating ops are not. **Do** document when: read-only-looking op mutates internally (e.g., LRU `Lookup`), API provides internal synchronization (document once on the type if whole type is safe), or an interface requires caller implementations to be goroutine-safe.
- **Cleanup**: Explicitly document caller cleanup obligations (`Call Stop to release...`, `Caller should close resp.Body...`) with usage snippet if non-obvious.
- **Errors**: Document returned sentinels (`io.EOF`) and concrete error types **including pointer vs value receiver** (`*PathError` vs `PathError`, critical for `errors.As`/`errors.Is`). Put package-wide error conventions in the package doc comment.

### Godoc Formatting & Preview
- Preview rendered docs with `pkgsite`.
- Blank comment line (`//`) separates paragraphs.
- Indent 2 extra spaces for verbatim blocks (code snippets, lists, tables); prefer runnable `Example*` tests in `*_test.go` with `// Output:` when possible.
- Headings: single capitalized line, no punctuation except `()` and `,`, followed by a blank comment line and paragraph.

### Signal Boosting
- Add an inline comment when code resembles a common idiom with a subtle twist:
  ```go
  if err := doSomething(); err == nil { // if NO error
  ```
