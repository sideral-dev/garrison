# Variable Declarations, API Arguments, CLIs & Strings

## Variable Declarations
- **Non-zero locals**: prefer `i := 42` over `var i = 42`.
- **Zero values**: use `var` (`var coords Point`, `var primes []int`) to signal "empty, ready for later use" (e.g., `json.Unmarshal(data, &coords)`), not clunky `Point{X: 0, Y: 0}` or `[]int(nil)`.
- **Non-copyable struct fields** (`sync.Mutex`): embed as value field (`mu sync.Mutex`) for zero-value readiness, and pass the enclosing struct by pointer (`*Counter`) with pointer receivers.
- **Declaring pointers upfront**: if a local struct is returned as `*T` or always passed as `&x`, initialize as pointer upfront (`c := new(Counter)` or `&Counter{}`). Always hold protobuf messages as pointers (`*pb.Bar` implements `proto.Message`, `pb.Bar` does not).
- **Maps**: safe to read from `nil` map; must initialize (`make`/`map[K]V{}`) before writing.
- **Composite literals vs `new`**: use composite literals when initial elements/fields are known. For zero-value pointers, both `&T{}` and `new(T)` are fine; `new(T)` hints that non-empty values require a constructor/builder (`new(bytes.Buffer)`, `new(pb.Message)`).
- **Size hints**: preallocate (`make([]T, 0, n)`, `make(map[K]V, n)`) only when empirically justified or exact final size is known (e.g., map->slice conversion). Over-allocating wastes memory and can hurt performance; benchmark when unsure.
- **Channel direction**: always specify `<-chan T` or `chan<- T` in function parameters/returns when possible—catches misuse (like closing a receive-only channel) at compile time and documents ownership.

## Function Argument Lists
Avoid long parameter lists (hard to read, easy to swap adjacent same-type params). First consider splitting one complex function into simpler ones sharing an unexported helper. Otherwise choose between:

### Option Structure
Pass a struct as the **last** argument (never put `context.Context` inside an option struct; export struct only if function is exported):
```go
func EnableReplication(ctx context.Context, opts ReplicationOptions)
```
**Prefer when**:
- All callers must specify one or more options.
- Many callers specify many options.
- Options are shared across multiple functions.
Benefits: named fields prevent swapping, omit defaults, clean per-field docs, grows without breaking callers.

### Variadic Functional Options
Export option type (`type ReplicationOption func(*replicationOptions)`) and constructors returning it; keep target struct unexported by default to restrict option authoring to your package:
```go
type replicationOptions struct {
    readonlyCells     []string
    replicateExisting bool
}

type ReplicationOption func(*replicationOptions)

func ReadonlyCells(cells ...string) ReplicationOption {
    return func(o *replicationOptions) { o.readonlyCells = append(o.readonlyCells, cells...) }
}

func ReplicateExisting(enabled bool) ReplicationOption {
    return func(o *replicationOptions) { o.replicateExisting = enabled }
}

var DefaultReplicationOptions = []ReplicationOption{ReplicateExisting(false)}

func EnableReplication(ctx context.Context, cfg *Config, primary []string, opts ...ReplicationOption) {
    var options replicationOptions
    for _, opt := range DefaultReplicationOptions {
        opt(&options)
    }
    for _, opt := range opts {
        opt(&options)
    }
}
```
**Prefer when** (worth the extra boilerplate):
- Most callers pass zero options / most options are rare.
- Large number of options, multi-arg options (`Translate(dx, dy)`), or options needing validation (returning `error`) or heavy docs.
- External packages should be able to supply custom options (export target or use interface).
Rules for variadic options:
- Accept explicit values rather than presence-only toggles (`FailFast(bool)` over `EnableFailFast()`, `Format(log.Capacitor)` over `CapacitorFormat()`) so callers can compose options dynamically.
- Apply defaults first, then user options in order; for non-cumulative conflicts, **last wins**.

## Complex Command-Line Interfaces (Subcommands)
- Prefer `github.com/google/subcommands` (Go flag style, simple, receives `context.Context` as parameter) unless extra features are needed.
- If using `github.com/spf13/cobra` (getopt flag style): obtain context via `cmd.Context()`, **never** `context.Background()`.
- Do not put every subcommand in its own package automatically. Separate core library code from CLI code so the CLI is just a thin client of the library.

## String Concatenation
- **`+`**: simple concatenation of a few strings (no import needed: `"projectid: " + p`).
- **`fmt.Sprintf`**: structured formatting with multiple values (`fmt.Sprintf("%s [%s:%d]-> %s", ...)`). If writing to an `io.Writer`, write directly with `fmt.Fprintf` instead of allocating a temporary string.
- **`text/template` / `safehtml/template`**: complex structured/HTML formatting.
- **`strings.Builder`**: piecemeal/loop construction (amortized O(n) vs quadratic `+`/`Sprintf`); works directly with `fmt.Fprintf(b, ...)`.
- **Backtick raw literals** (`` `...` ``): constant multiline strings (never `"" + "line\n" + ...`).
