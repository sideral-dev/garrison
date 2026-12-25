---
name: google-go-guide
description: Canonical normative Google Go Style Guide core rules and readability principles. Use when writing, reviewing, or refactoring Go code to enforce baseline formatting, MixedCaps, line length, naming, local consistency, and principle priority (Clarity > Simplicity > Concision > Maintainability > Consistency).
metadata:
  source: https://google.github.io/styleguide/go/guide
---

# Google Go Style Guide

Normative and canonical authority for Go style. Takes precedence over Style Decisions and Best Practices on conflicts.

## Principle Priority

Resolve readability trade-offs in strict order:
1. **Clarity** — purpose ("what") and rationale ("why") are obvious to the reader.
2. **Simplicity** — simplest solution meeting behavior and performance goals (prefer least mechanism).
3. **Concision** — high signal-to-noise ratio; surface salient details.
4. **Maintainability** — safe to modify, minimal coupling/dependencies, clear assumptions, no hidden single-char traps.
5. **Consistency** — tie-breaker only; never overrides principles 1–4 or documented style rules.

## Core Guidelines

### Formatting
- Format all Go source with `gofmt`.
- Format generated code too (e.g., `go/format.Source`).

### MixedCaps
- Always use `MixedCaps` (exported) or `mixedCaps` (unexported/local), never `snake_case` or `ALL_CAPS`:
  - Constants: `MaxLength` / `maxLength` (not `MAX_LENGTH` / `max_length`).
- Exemptions (do not copy into human-written code): generated Protocol Buffer APIs, OS/syscall stdlib interfaces (`syscall` constants).

### Line Length
- No fixed line-length limit for Go code.
- If a line feels too long, **refactor** rather than wrap; if already practically minimal, leave it long.
- Never split a line:
  - Before an indentation change (function signature, `if`/`for` condition).
  - To break a long string literal (e.g., URL) into shorter lines.

### Naming
- Keep names shorter than in other languages while staying context-aware.
- Avoid repetition at the call site; do not repeat concepts already clear from package, receiver, or type context.

### Local Consistency
- Where the guide is silent, match the consistent local stance (file/package/project) if one exists; otherwise author's choice.
- Valid local choices: `%s` vs `%v` for error formatting; buffered channels vs mutexes.
- Invalid local choices (never override guide): artificial code line-length caps; assertion-based testing libraries.
- Existing style deviations: if a change worsens a deviation, exposes it on more API surfaces, spreads it to more files, or introduces a bug, local consistency does NOT justify keeping it—clean up in the same change, refactor beforehand, or avoid expanding it.

## Detailed Reference

- Read `references/principles.md` when resolving principle trade-offs, justifying complexity or interfaces, applying Least Mechanism, refactoring subtle readability hazards, or deciding when comments add vs obscure clarity.
