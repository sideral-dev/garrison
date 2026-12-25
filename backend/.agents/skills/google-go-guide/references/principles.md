# Go Style Principles Reference

Apply in strict priority order: **Clarity > Simplicity > Concision > Maintainability > Consistency**.

## 1. Clarity

Optimize for the reader, not the writer. Cover two facets:
- **What** the code does: clarify non-obvious behavior via descriptive names, logical whitespace/comments, or extracting cohesive functions.
- **Why** the code does it: explain non-obvious rationale—language nuances (e.g., closure capturing a loop variable far away), business-logic nuances (e.g., real user vs impersonated user in ACL checks), performance-driven intricacy, or subtle type conversions.
- Avoid redundant comments that restate the code, contradict it, or add maintenance drag; let self-describing names speak.
- Keep ordinary code uniform so genuinely unusual patterns (e.g., performance optimizations) visually signal "read carefully."
- Prefer runnable `Example` tests in-package—they surface in godoc and stay verified by `go test`.

## 2. Simplicity

Write the simplest code that satisfies behavior and performance requirements:
- Easy to read top-to-bottom without memorizing preceding context or assuming prior knowledge.
- No unnecessary abstraction layers, no names calling attention to mundane details, clear value/decision flow, self-standing docs, useful errors and test failures, avoid "clever" code.
- Deliberate complexity (performance hotspots, serving disparate callers) is allowed when justified—document the rationale, invariants, and care required, and add tests/examples showing simple vs complex usage.
- If implementation feels overly complex for a simple goal, re-examine the design.
- Balance implementation simplicity vs API call-site simplicity intentionally.

### Least Mechanism
Prefer the most standard tool (complexity is easy to add later, hard to remove):
1. Core language construct (`slice`, `map`, `chan`, `struct`, loop).
2. Standard library (`net/http`, `text/template`, etc.).
3. Existing core codebase library before adding a new dependency or custom abstraction.

Examples:
- Override a bound flag variable directly in tests rather than calling `flag.Set` (unless testing the CLI itself).
- Use `map[T]bool` for simple set membership; introduce a set library only for complex set operations.

## 3. Concision

Maximize signal-to-noise ratio. Eliminate: repetitive code, extraneous syntax, opaque names, unnecessary abstraction, excessive whitespace.
- Factor repetitive logic (e.g., table-driven tests) so differences stand out immediately—choose table fields that keep cases readable.
- Use standard idioms readers recognize instantly (`if err := do(); err != nil`).
- **Signal boosting**: when code looks like a common idiom with a subtle inversion, add an inline comment so readers don't skim past it:
  ```go
  if err := doSomething(); err == nil { // if NO error
      // ...
  }
  ```

## 4. Maintainability

Code is edited far more often than written:
- Design APIs to evolve gracefully; map abstractions to the **problem structure**, not the code structure.
- Avoid unnecessary coupling, unused features, and dependencies on internal/undocumented behavior; fewer imports = fewer behavioral failure modes.
- Abstractions (interfaces/types) erase context—IDEs cannot jump to concrete implementations or docs. Only introduce them when value outweighs indirection cost, and document behavioral contracts clearly.
- Do not hide critical logic or edge cases inside opaque helpers or single-character traps:
  ```go
  // Bad: easy to miss `=` vs `:=`
  if user, err = db.UserByID(userID); err != nil { ... }
  // Good: explicit assignment
  u, err := db.UserByID(userID)
  if err != nil {
      return fmt.Errorf("invalid origin user: %s", err)
  }
  user = u

  // Bad: easy to miss `!` inside compound expression
  leap := (year%4 == 0) && (!(year%100 == 0) || (year%400 == 0))
  // Good: named intermediate booleans
  var (
      leap4   = year%4 == 0
      leap100 = year%100 == 0
      leap400 = year%400 == 0
  )
  leap := leap4 && (!leap100 || leap400)
  ```
- Use predictable names: reuse identical parameter and receiver names for the same concept across a package to aid reading and refactoring.
- Maintain comprehensive tests with actionable failure diagnostics.

## 5. Consistency

- Break ties in favor of consistency across the broader codebase, team, package, and file.
- Package-level consistency is most immediately noticeable (do not solve the same problem multiple ways or use multiple names for one concept in the same file/package).
- Never let local consistency override principles 1–4 or documented global style rules.
