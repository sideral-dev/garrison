# Global State & Interfaces

## Global State
Avoid APIs backed by package-level state; expose instantiable types (`r := sidecar.New()`) and pass dependencies explicitly via constructors, parameters, or config structs. Legacy/stdlib globals are **not** precedent for new APIs.

### Problematic Forms
- Exported or unexported mutable top-level vars controlling package behavior (`var Sinks []Sink`).
- Global service locators (`var registry = make(map[string]*Plugin)`).
- Global callback registries (`OnUnhealthy(f func())`).
- Thick-client singletons for backends/storage/DB (`func Client() *Client`).

### Litmus Tests
Package-level state is **unsafe** if:
- Independent functions in the same program interact through it.
- Independent tests interfere through it (breaks ordering, `-run` filtering, parallelism, sharding).
- Users want to swap it for a test double.
- Users must worry about startup ordering (`init`, flag parsing).

Rare **safe** exceptions (when all unsafe conditions above are avoided):
- Logically constant data.
- Observable behavior is stateless (e.g., private cache where hit vs miss is indistinguishable).
- Does not bleed into external/shared resources (files, shared sidecar processes).
- No expectation of deterministic behavior (e.g., `math/rand`).
- Pure, idempotent, stateless format registries unlikely to be doubled (e.g., `image.RegisterFormat` for PNG).

### Providing a Default Instance (Only When Convenience Justifies It)
Must satisfy all 4 rules:
1. Provide isolated instantiable API first (e.g., `http.ServeMux`).
2. Package-level API is strictly a thin proxy over a default instance (`http.Handle` -> `http.DefaultServeMux`).
3. **Only binaries** may call the package-level API; libraries (especially infrastructure libraries) must accept instances explicitly.
4. Document and enforce lifecycle/concurrency invariants, and provide a reset API for tests.

## Interfaces

### Avoid Unnecessary Interfaces
- Do not create `type Service interface` / `Repository` just because of a design pattern—start with concrete types.
- Reuse existing interfaces (e.g., generated RPC interfaces); never wrap generated RPC clients in manual interfaces for testing (use real transports).
- Do not export test-only backdoor interfaces or test doubles alongside production types; test via the real type's public API, or put test doubles in a dedicated `<pkg>test` package when real usage is impractical.

**Valid reasons to introduce an interface**:
1. Two or more concrete implementations handled by the same logic (consumer defines).
2. Hiding a massive concrete API surface when a function needs only 1–2 methods (consumer defines).
3. Breaking a circular dependency between packages (producer defines—but first check if packages were over-split).

### Ownership & Visibility
- Keep package-internal interfaces **unexported** (exporting commits you to a public API).
- **Consumer defines the interface** with only the methods it actually calls.
- **Producer exports an interface** only when:
  - **The interface is the product/protocol** (`io.Writer`, `hash.Hash`, protobuf service contracts) with canonical behavioral docs. In large systems, put protocol interfaces in a standalone implementation-free package so clients don't pull in heavy deps.
  - **Preventing bloat**: many packages would otherwise copy identical mirrored interfaces for the same dependency.
  - **Breaking an import cycle**.

### Designing Effective Interfaces
- **Keep interfaces small** and composable.
- **Document thoroughly**:
  - Single-method interface: document contract, edge cases, errors, concurrency on the interface type.
  - Multi-method interface: document every method individually.
  - Unexported interfaces: still document them for maintainers.
- **Accept interfaces, return concrete types** so callers retain full access to methods/fields while still passing the value into any interface.

**Idiomatic exceptions for returning an interface**:
1. **Encapsulation**: `error` interface (always); or hiding dangerous internal-orchestration methods (e.g., `ThrottledReader.Refill`) / allowing provider swaps—only when exposing concrete methods would genuinely break integrity or maintainability (not rote encapsulation).
2. **Runtime polymorphism**: factories, strategies, commands, chaining APIs returning different concrete implementations at runtime (avoid if one concrete type like `database/sql.DB` handles it cleanly internally).
3. **Breaking circular dependencies**: returning an interface avoids importing a package that imports yours (first verify package boundaries aren't over-fragmented).
