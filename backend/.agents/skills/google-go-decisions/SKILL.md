---
name: google-go-decisions
description: Normative Google Go Style Decisions covering naming, comments, imports, errors, language idioms, common libraries (flags, logging, context, crypto/rand), and testing. Use when writing, reviewing, or refactoring Go code to apply specific Google Go readability rulings and avoid common review issues.
metadata:
  source: https://google.github.io/styleguide/go/decisions
---

# Google Go Style Decisions

Normative rulings subordinate to the canonical Go Style Guide (`google-go-guide` wins on conflicts).

## Always-Apply Baseline Rules

- **Identifiers**: No underscores (except `_test` packages, `Test_`/`Benchmark_`/`Example_` names, OS/cgo interop, filenames). Constants use `MixedCaps`/`mixedCaps` (no `ALL_CAPS`, no `k` prefix). Initialisms stay uniform case (`URL`/`url`, `ID`/`id`, `XMLAPI`/`xmlAPI`; mixed-case prose initialisms keep prose case unless exportedness changes first letter: `DDoS`/`ddos`, `iOS`/`IOS`, `gRPC`/`GRPC`).
- **Packages & Imports**: Lowercase alphanumeric unbroken package names (no underscores, no `util`/`common`/`helper`). Group imports: stdlib, other, protos (`*pb`), blank (`_`). Never use `import .`. Use `import _` only in `main`, tests, `embed`, or `nogo` bypass.
- **Receivers & Getters**: 1–2 letter receiver name matching type, consistent across all methods; omit name if unused (never `_`). No `Get`/`get` prefix unless concept is literally "get" (e.g., HTTP GET); use `Compute`/`Fetch` if expensive/blocking.
- **Errors**: Return `error` (never concrete error type) as last return value; no in-band sentinel values like `-1`/`""`. Error strings: lowercase start (unless exported name/proper noun/acronym), no trailing punctuation. Handle every error explicitly (comment if intentionally discarding with `_`). Indent error path, keep happy path unindented.
- **Language**: Prefer `var s []T` over `[]T{}`; treat `nil` and empty slice identically (`len(s) == 0`). Never `panic` for normal errors. Use `any` over `interface{}`. Use `%q` for human-facing strings. Prefer synchronous functions; make goroutine exit lifetimes obvious.
- **Context**: `ctx context.Context` is always first parameter (even before `t *testing.T` in test helpers); never store in structs; never create custom context types.
- **Testing**: Standard `testing` package only (no assertion libraries). Format failures as `YourFunc(%v) = %v, want %v` (got before want), prefer `t.Error` over `t.Fatal` to keep going, use `cmp.Equal`/`cmp.Diff` (with `(-want +got)` legend) instead of `reflect.DeepEqual`.

## Progressive Reference Routing

Load only the reference file matching your current task:

| When working on... | Read |
|---|---|
| Naming (packages, receivers, constants, initialisms, variables, repetition), doc/package comments, named result params, or imports | `references/naming-comments-imports.md` |
| Returning/handling errors, error strings, in-band errors, or error control flow | `references/errors.md` |
| Literals, nil slices, indentation/line breaks, copying, panics/`Must`, goroutines, interfaces, generics, value vs pointer params/receivers, `switch`, sync funcs, type aliases, `%q`/`any` | `references/language.md` |
| Flags, logging, `context.Context` (entrypoints, tests, cleanup, detachment), or `crypto/rand` | `references/common-libraries.md` |
| Writing/reviewing Go tests (failure messages, `cmp`, error semantics, subtests, table-driven tests, helpers, test packages) | `references/testing.md` |

## Non-Decisions (Do Not Nitpick)

Author's choice (stay locally consistent):
- `var i int` vs `i := 0` for local zero-value initialization.
- `&File{}` vs `new(File)`; `map[string]bool{}` vs `make(map[string]bool)`.
- `cmp.Diff(want, got)` vs `cmp.Diff(got, want)` — either is fine if the failure message includes a matching legend (`(-want +got)` or `(-got +want)`).
- `errors.New("foo")` vs `fmt.Errorf("foo")` for static strings.
