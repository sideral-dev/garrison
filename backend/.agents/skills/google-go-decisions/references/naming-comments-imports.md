# Naming, Commentary & Imports

## Naming

### Underscores
Do not use underscores in Go identifiers. Only 3 exceptions:
1. Packages only imported by generated code (incl. `_test` test packages).
2. `Test*`, `Benchmark*`, `Example*` function names in `*_test.go`.
3. Low-level OS/cgo interop (e.g., `syscall`).
Source filenames are not Go identifiers and may use underscores.

### Package Names
- Concise, all lowercase letters and numbers only, unbroken (`tabwriter`, `k8s`, `oauth2`; never `tab_writer` or `tabWriter`).
- Avoid names shadowed by common locals (`usercount` over `count`).
- Avoid uninformative names (`util`, `utility`, `common`, `helper`, `model`, `testhelper`).
- Importing a package with underscores (generated/3P): must rename at import time to a compliant local name, consistently across files.
- `_test` exceptions: black-box unit tests (`linkedlist_test`, not `linked_list_test`), integration tests (`linked_list_service_test`), package doc examples (`_test`).

### Receiver Names
- 1–2 letter abbreviation of the type (`(t Tray)`, `(ri *ResearchInfo)`, `(w *ReportWriter)`), never `this`/`self`/`me`.
- Identical across all methods on that type.
- If unused, omit the name (`func (Tray) Foo()`), never `_`.

### Constant Names
- Use `MixedCaps`/`mixedCaps` — never `MAX_PACKET_SIZE`, `kMaxSize`, or `KMaxSize`.
- Name by role, not value (bad: `const Twelve = 12`, `UserNameColumn = "username"` if value is self-explanatory).
- Exemptions (do not copy): generated protos, `syscall`.

### Initialisms
Uniform case within each initialism; mixed-case prose initialisms (`DDoS`, `iOS`, `gRPC`) keep prose case unless exportedness flips the first letter, in which case all letters take that case:
- `XMLAPI` (exported) / `xmlAPI` (unexported) — never `XmlApi`, `XMLApi`, `xmlapi`
- `IOS` / `iOS` — never `Ios`, `IoS`, `ios`
- `GRPC` / `gRPC` — never `Grpc`, `grpc`
- `DDoS` / `ddos` — never `DDOS`, `Ddos`, `dDoS`
- `ID` / `id`, `DB` / `db`, `Txn` (not `TXN`)

### Getters
- Omit `Get`/`get` prefix unless underlying concept is "get" (e.g., HTTP GET): `Counts()` not `GetCounts()`.
- Use `Compute` or `Fetch` for expensive computation or remote/blocking calls.

### Variable Names
- Length proportional to scope size (small: 1–7 lines, medium: 8–15, large: 15–25, very large: >25) and inversely proportional to usage count.
- More/similar variables in scope -> longer disambiguating names (`userCount`, `projectCount`).
- Well-known unambiguous shortenings (`db` when one DB exists) stay clear even in large scopes; never arbitrarily drop letters (`Sandbox`, not `Sbx`).
- Reflect what the variable holds/means locally, not where it came from (e.g., proto field name).
- Omit type/type-like words (`users` not `userSlice`; `userCount` not `numUsers`/`usersInt`), except when two representations coexist in scope (`limitRaw`/`limitStr` + `limit`).
- Single-letter names are idiomatic for: receivers, `r` (`io.Reader`/`*http.Request`), `w` (`io.Writer`/`http.ResponseWriter`), integer loop indices (`i`, `x`, `y`), short-scope range vars (`for _, n := range nodes`).

### Repetition
Evaluate repetition at the call site:
- **Package + symbol**: `widget.New` (not `widget.NewWidget`), `widget.NewWithName`, `db.Load` (not `db.LoadFromDatabase`), `goatteleport.Count`. Single main type named after package -> constructor is `New`.
- **Variable + type**: `var users int`, `var name string`, `var primary *Project`.
- **Context + local**: in `ads/targeting/revenue/reporting`, use `type Report struct{}`; method `(p *Project) Name()` not `ProjectName()`; in `sqldb`, `type Connection struct{}` not `DBConnection`.

## Commentary

### Comment Line Length
- No hard limit, but wrap prose paragraphs (80 or 100 cols common; be consistent per file) so narrow viewers don't horizontally scroll.
- Do not break long literals like URLs.

### Doc Comments & Sentences
- Required on all top-level exported symbols and unobvious unexported types/funcs.
- Doc comments must be complete capitalized, punctuated sentences starting with the symbol name (optional leading article "A"/"An"/"The").
- Exception: sentence starting with an uncapitalized identifier is okay at paragraph start (useful for unexported doc comments so later exporting is a simple rename).
- Struct field group comments apply to the following group; simple end-of-line field comments may be unpunctuated phrases (`PageLength int // lines per page (optional; default: 20)`).
- Godoc formatting: indent lists and code snippets; avoid decorative markup.

### Examples
- Provide runnable `Example*` tests in `*_test.go` (not production files) so they render in Godoc and run with `go test`. If infeasible, indent formatted code in comments.

### Named Result Parameters
- Omit when function name + types are clear (`func (n *Node) Parent() (*Node, error)`).
- Useful when: returning multiple values of the same type (`(left, right *Node, err error)`), caller must act on a return value (`(ctx Context, cancel func())` — though a named type like `CancelFunc` is often even clearer), or a `defer` closure modifies the return value.
- Never name results just to avoid local `var` declarations or to enable naked returns.
- Naked returns are acceptable only in small functions; use explicit `return` in medium+ functions.

### Package Comments
- Immediately above `package <name>` with no blank line between.
- Exactly one per package (put in primary file or `doc.go`).
- Library packages: `// Package foo ...`
- `main` packages: reference the binary name (`// Binary foo ...`, `// The foo command ...`, `// Command foo ...`; capitalize if binary name is first word).
- Block `/* ... */` comments are acceptable when containing copy-pasteable CLI commands or templates.
- File-wide maintainer comments go *after* `import` declarations (hidden from Godoc).

## Imports

### Import Renaming
- Avoid renaming unless needed; local alias must obey package naming rules (lowercase, no underscores) and stay consistent across files.
- **Must rename** to resolve collisions (prefer renaming the most local/project-specific package).
- **Must rename** generated proto packages to remove underscores with `pb` suffix (`foosvcpb "path/to/foo_service_go_proto"`).
- **May rename** sparingly if name is uninformative (`core ".../core/v1"`) and surrounding code lacks context (better: rename the package itself).
- Colliding with a common local variable (`url`, `ssh`) that must stay in scope while package is used: add `pkg` suffix (`urlpkg`).

### Import Grouping (strict order, blank line between groups)
1. Standard library
2. Project and third-party packages
3. Protocol Buffer imports (`foopb "..."`)
4. Side-effect blank imports (`_ "..."`)

```go
import (
    "fmt"
    "os"

    "golang.org/x/text/encoding"
    "google.golang.org/protobuf/proto"

    foopb "myproj/foo/proto/proto"

    _ "myproj/rpc/protocols/dial"
)
```

### Blank Imports (`import _`)
- Allowed **only** in `package main` or tests that need them (e.g., `time/tzdata`, `image/jpeg`).
- Never in library packages (prevents dependency bloat and test conflicts); document in library docs if callers need a side-effect import.
- Only 2 exceptions: `import _ "embed"` when using `//go:embed`, and `nogo` static-checker bypass.

### Dot Imports (`import .`)
- **Forbidden.** Always qualify imported identifiers explicitly.
