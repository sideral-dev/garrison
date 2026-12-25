---
name: use-modern-go
description: Write garrison backend Go with the idioms of the Go version in backend/go.mod (JetBrains Modern Go Guidelines), not older patterns. Use before writing, changing or refactoring any Go code in backend/, and again before calling a Go change done.
---

# Use modern Go

Adapted from the `use-modern-go` skill of JetBrains Modern Go Guidelines
(`github.com/JetBrains/go-modern-guidelines`). The CLI is pinned in `tools.mk`; the make
target installs it on first use, so no plugin or wrapper is needed.

The guidelines are the source of truth for modern Go style, including idioms newer than
your training data. Treat them as authoritative for the code you write.

1. **List** the guidelines for the module's Go version, before editing:
   `make -C backend modern-go`. Read the whole output, newest first. Do not cut it with
   `head`, `tail`, `grep` or similar: older entries still apply.
2. **Explain** a guideline when you are unsure whether it fits, and always before
   skipping one that looks relevant: `make -C backend modern-go ID="errors_as_type json_v2"`.
   Ask only for the IDs you need.
3. **Apply** every guideline that fits the code you write, even where nearby code uses
   the older pattern. Skip one only when it would not compile, would change behaviour,
   or does not fit the code. Code that has not been released is new code: a guideline
   that spares "existing code" (`json_v2`) protects what clients already rely on, not
   what was written earlier in the same change.
4. **Repo rules win** where they differ (`backend/AGENTS.md`, `.golangci.yml`):
   - Time comes from `clock.Clock`, so `time.Since`, `time.Until` and `time.Tick` are not
     used (`time.Now` is a lint error).
   - Generated code (`internal/gen`) is never edited; change the spec or the SQL and run
     `make -C backend generate`.
5. **Check at the end** of every Go change: run `make -C backend modern-go` again and go
   through each changed file against every guideline in the list. The CLI does not read
   code, so this review is the check. Apply what fits; for each guideline that looks
   relevant but is skipped, say why when you report the change.
6. **Then** `make -C backend check-fast`. The `modernize` linter flags many older idioms;
   the guidelines also cover newer ones it does not.
