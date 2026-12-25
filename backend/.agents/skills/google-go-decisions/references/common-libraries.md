# Common Libraries

## Flags
- Flag names use `snake_case`; bound Go variables use `mixedCaps`:
  ```go
  var (
      pollInterval = flag.Duration("poll_interval", time.Minute, "Interval to use for polling.")
  )
  ```
- Define flags **only** in `package main` (or binary entrypoint). Never define flags in library packages—configure libraries via function arguments or config structs. (In the rare unavoidable exception, prefix the flag name with the package name.)
- Place global flag declarations in their own `var (...)` block immediately after imports.

## Logging
- Google's `log` (OSS equivalent: `glog`) provides:
  - `log.Fatal` / `log.Fatalf`: abort with stack trace.
  - `log.Exit` / `log.Exitf`: exit without stack trace (calls `os.Exit`, skips `defer`).
  - No `log.Panic`.
- Prefer non-formatting variants when no formatting is needed (`log.Info(v)` over `log.Infof("%v", v)`).

## Contexts
`context.Context` carries credentials, tracing, deadlines, and cancellation across call chains.
- **Position**: Always the **first** parameter (`func F(ctx context.Context, ...)`), including in test helpers (`func helper(ctx context.Context, t *testing.T, ...)`).
- **Exceptions** where context comes from an existing object or entrypoint:
  - HTTP handlers: `req.Context()`.
  - Streaming RPCs: `stream.Context()`.
  - Tests/benchmarks/fuzzers: `t.Context()` / `(testing.TB).Context()` (prefer innermost test/subtest context over `context.Background()`).
  - Entrypoints (`main`, `init`): `context.Background()`.
- **Do not create `context.Background()` mid-callchain** in libraries; propagate caller's context.
- **Cleanup caveat**: `t.Context()` is canceled *before* `t.Cleanup` runs. Inside cleanup callbacks, use `context.Background()` or `context.WithoutCancel(ctx)` to preserve values without cancellation.
- **Background work after parent cancel**: detach context (e.g., `context.WithoutCancel` / internal detachment package) instead of fabricating a fresh `context.Background()`.
- **Never store `context.Context` in a struct**: pass it to each method instead (only rare exception: forced by an external/stdlib interface signature).
- Contexts are immutable and safe to pass to multiple calls sharing deadline/cancellation/trace.
- **Custom contexts — zero exceptions**: Never define custom context types or accept interfaces other than `context.Context`. Pass app data via parameters, receiver, or context values if appropriate.

## `crypto/rand`
- Never use `math/rand` for keys or secrets (even throwaway ones—unseeded is predictable, `time`-seeded has low entropy).
- Use `crypto/rand.Read` and encode text via `%x`, `hex.EncodeToString`, or `base64.StdEncoding.EncodeToString`:
  ```go
  buf := make([]byte, 16)
  if _, err := rand.Read(buf); err != nil {
      log.Fatalf("Out of randomness, should never happen: %v", err)
  }
  return hex.EncodeToString(buf)
  ```
