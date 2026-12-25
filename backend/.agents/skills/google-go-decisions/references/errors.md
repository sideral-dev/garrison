# Errors

## Returning Errors
- Signal failure with `error` as the **last** return value (`func Good() (*Result, error)`).
- Return `nil` on success. When returning a non-nil `error`, callers must treat other return values as unspecified unless documented otherwise (conventionally return zero values).
- Exported functions must return the `error` interface type, **never** a concrete error type (e.g., `*os.PathError`), because a typed `nil` pointer wrapped in `error` becomes a non-nil interface value.
- Functions accepting `context.Context` should usually return `error` so callers can detect cancellation.

## Error Strings
- Do **not** capitalize the first word (unless it begins with an exported identifier, proper noun, or acronym) and do **not** end with punctuation—error strings are typically embedded inside surrounding context.
  - Bad: `fmt.Errorf("Something bad happened.")`
  - Good: `fmt.Errorf("something bad happened")`
- Full display messages (logs, test failures, API/UI responses) are typically capitalized unless starting with an unexported identifier:
  - `log.Errorf("Operation aborted: %v", err)`
  - `t.Errorf("arrangeInputs(%q) = %v, want %v", args, got, want)`

## Handle Errors
- Make a deliberate choice for every returned error:
  1. Handle immediately.
  2. Return to caller.
  3. In exceptional cases, call `log.Fatal` or (rarely) `panic`.
- Do not discard with `_`. In the rare case where ignoring is guaranteed safe (e.g., `(*bytes.Buffer).Write`), add an inline comment explaining why:
  ```go
  n, _ := b.Write(p) // never returns a non-nil error
  ```

## In-Band Errors
- Avoid sentinel return values (`-1`, `""`, `nil`) to signal missing/failed results—callers can accidentally pass them into the next call (`Parse(Lookup(missing))`).
- Return `(value, ok bool)` when no explanation is needed, or `(value, error)` when explanation is needed, with `ok`/`error` last. The compiler then forces callers to unpack and check.

## Indent Error Flow
- Handle errors/terminal checks (`return`, `continue`, `panic`, `log.Fatal`) first inside `if`, keeping the normal path unindented after the `if` (no `else` wrapping the happy path):
  ```go
  if err != nil {
      return err
  }
  // normal code
  ```
- When a variable is used across more than a few lines, declare it before the `if` rather than using `if x, err := f(); err != nil { ... } else { ... }`:
  ```go
  x, err := f()
  if err != nil {
      return err
  }
  // use x across multiple lines
  ```
