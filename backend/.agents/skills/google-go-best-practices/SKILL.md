---
name: google-go-best-practices
description: Auxiliary Google Go Style Best Practices for idiomatic design patterns and trade-offs across naming, package sizing, error wrapping, documentation, declarations, option APIs, testing, string building, global state, and interfaces. Use when designing Go APIs, packages, error handling, tests, or refactoring Go code beyond baseline rules.
metadata:
  source: https://google.github.io/styleguide/go/best-practices
---

# Google Go Best Practices

Auxiliary, non-normative design patterns and trade-offs supplementing `google-go-guide` and `google-go-decisions`. Apply with judgment for each use case.

## Core Pattern Summary

- **Naming & Packages**: Omit package, receiver, param, and return types from function/method names (noun for returning, verb for doing; type suffix only when disambiguating overloads). Avoid `util`/`common`/`helper` packages. Put test doubles in `<pkg>test` packages. Watch for `:=` inner-scope shadowing vs stomping.
- **Errors**: Give inspectable errors structure (sentinels or custom types)—never match error strings. Omit stop words (`failed to`, `couldn't`) and info already in inner error. Use `%v` at system boundaries / opaque annotations; `%w` only when callers should unwrap (put `%w` at end, except sentinel categorization at start). Don't both log and return an error.
- **Documentation**: Document non-obvious behavior, cleanup obligations, concurrency exceptions, and concrete/sentinel error types (note pointer vs value receivers). Omit obvious defaults (context cancellation -> `ctx.Err()`, read-only = concurrent-safe, mutating = unsafe). Signal-boost subtle checks (`err == nil // if NO error`).
- **Declarations & APIs**: `:=` for non-zero locals; `var` for ready-to-use zero values; composite literals for known elements; `make` size hints only with empirical/known sizing. Always specify channel direction (`<-chan`, `chan<-`). Replace long param lists with option structs or variadic functional options.
- **Strings**: `+` for few strings, `fmt.Sprintf`/`fmt.Fprintf` for formatting, `strings.Builder` for loops/piecemeal, backticks for multiline constants.
- **Testing**: Keep pass/fail checks inside `Test*` (helpers do setup/cleanup with `t.Helper()` + `t.Fatal`; validation helpers return `error`/`cmp.Option`). Use real transports against test-double servers. Never call `t.Fatal` from spawned goroutines. Scope setup to tests that need it (`sync.Once` before `TestMain`, never `init`).
- **Global State & Interfaces**: Inject state via instances, not package-level vars/singletons/registries. Avoid premature interfaces; consumer defines minimal interfaces; accept interfaces, return concrete types (exceptions: encapsulation, runtime polymorphism, breaking import cycles).

## Progressive Reference Routing

Load only the reference file matching your current task:

| When working on... | Read |
|---|---|
| Function/method naming, test-double package naming, variable shadowing, package/file sizing, or proto/gRPC imports | `references/naming-packages-imports.md` |
| Error structure, `%v` vs `%w`, `%w` placement, error logging/`log.V`, startup/panics/recover, or godoc conventions & signal boosting | `references/errors-and-docs.md` |
| Variable declarations, size hints, channel directions, option structs vs variadic options, subcommand CLIs, or string concatenation | `references/declarations-and-apis.md` |
| Test vs assertion helpers, extensible acceptance test APIs, real transports, `t.Error`/`t.Fatal`, goroutines in tests, or test setup scoping/`TestMain`/`sync.Once` | `references/testing.md` |
| Eliminating global state (litmus tests, default instances) or designing/owning/returning Go interfaces | `references/state-and-interfaces.md` |
