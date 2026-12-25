# Naming, Packages & Proto Imports

## Function & Method Naming
Evaluate at the call site; omit:
- Input/output types (unless disambiguating overloads), receiver type, and pointer-ness.
- Package name: `yamlconfig.Parse(input)` (not `ParseYAMLConfig`).
- Receiver name: `(c *Config) WriteTo(w io.Writer)` (not `WriteConfigTo`).
- Parameter names: `Override(dest, source *Config)` (not `OverrideFirstWithSecond`).
- Return type: `Transform(input *Config) *jsonconfig.Config` (not `TransformToJSON`).
- Disambiguate similar functions when needed: `WriteTextTo` / `WriteBinaryTo`.

Conventions:
- Returning a value -> noun-like (`(c *Config) JobName(key string) (string, bool)`, no `Get` prefix).
- Performing an action -> verb-like (`(c *Config) WriteDetail(w io.Writer)`).
- Type-differentiated overloads -> type suffix (`ParseInt`, `ParseInt64`); omit suffix on a clear primary version (`Marshal() ([]byte, error)` vs `MarshalText()`).

## Test Double & Helper Packages
- Name package `<orig>test` (e.g., `creditcardtest`, marked `testonly = True` in Bazel).
- Single doubled type (dumb data structs like `Card` need no double): use concise double name (`creditcardtest.Stub`, not `StubCreditCardService`).
- Multiple behaviors for one type: name by behavior (`AlwaysCharges`, `AlwaysDeclines`).
- Multiple doubled types in one package: include type (`StubService`, `StubStoredValue`).
- Local variables in tests: prefix to distinguish doubles from prod types (`var spyCC creditcardtest.Spy`, not `var cc`).

## Shadowing vs Stomping
- **Stomping** (reusing `:=` in the *same* scope with at least one new var, same type): OK when original value should no longer be accessible (e.g., unconditionally capping `ctx, cancel := context.WithTimeout(ctx, ...)`).
- **Shadowing** (using `:=` inside a nested `if`/`for` block): creates a *new* inner variable; outer variable remains unchanged after the block:
  ```go
  // Bad: inner ctx shadows parameter; outer ctx is unchanged after the if.
  if *shortenDeadlines {
      ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
      defer cancel()
      log.Info(ctx, "capped")
  }
  // Good: declare cancel separately and assign with `=`.
  if *shortenDeadlines {
      var cancel func()
      ctx, cancel = context.WithTimeout(ctx, 3*time.Second)
      defer cancel()
      log.Info(ctx, "capped")
  }
  ```
- Never name locals after stdlib/imported packages outside tiny scopes (`url := ...` blocks `net/url`).

## Utility Packages & Package Size
- Never name a package `util`, `helper`, `common`, `test` (fine only as part of a specific name like `spannertest`). Judge by how callsites read (`spannertest.NewDatabaseFromFile`, `elliptic.Marshal`).
- **Package boundaries**:
  - Group tightly coupled types or types clients always use together in one package (keeps internal helpers unexported; single godoc page). Litmus test: if callers must import both packages to use either meaningfully, merge them.
  - Split conceptually distinct domains into small packages whose name + type read well (`bytes.Buffer`, `ring.New`).
- **File boundaries**: No "one type per file" rule. Avoid multi-thousand-line monoliths and many tiny files. Group related code per file (`reader.go`, `writer.go`; optional `doc.go` for long package docs). Give each package its own directory if open-sourcing.

## Protocol Buffer & gRPC Imports
- Rename `go_proto_library` imports with `pb` suffix; `go_grpc_library` with `grpc` suffix:
  ```go
  import (
      foopb "path/to/package/foo_service_go_proto"
      foogrpc "path/to/package/foo_service_go_grpc"
  )
  ```
- Follow package naming rules (all lowercase, whole words, no underscores). Avoid overly cryptic aliases like `pb` or `xpb` in new code; when in doubt, use the proto package name up to `_go` + `pb` (`pushqueueservicepb`).
- Group/order per `google-go-decisions` (stdlib, other, protos, blank).
