# 00018 — Type-aware Go architecture checks

## Purpose

Prevent unsafe HTTP and TLS client construction in the Go backend. Matching source
names can miss a renamed import such as `secure "crypto/tls"` and flag an unrelated
struct with a field named `CurvePreferences`. Resolve the actual Go declarations
before reporting a violation.

## Design

Build a single vet driver in `backend/tools/architecture` using `go/analysis` and
`multichecker`. Share the inspector's syntax index between analyzers. Use `go/ast`
to locate declarations, literals, allocations and field accesses. Use `go/types` to
resolve aliases, identify built-in `new`, compare constants and determine which type
declares a promoted field. Scope exceptions by package identity and use physical
source locations when checking approved files.

Apply the rules to compiled production files, including generated callers. Allow
test files to construct deliberately noncompliant clients for negotiation tests.
Retain syntax checks for source files excluded by build constraints. Preserve the
existing SQL, migration, ACL and deployment checks.

## Rules

- **garrisontls** confines construction of `crypto/tls.Config` to
  `internal/platform/tlsconfig`. Outside that package reject writes to, or taking
  the address of, `MinVersion`, `CurvePreferences` and `InsecureSkipVerify`.
  Allow reads and unrelated fields with the same spelling.
- **garrisonhttp** confines construction of `net/http.Client` to the approved
  constructors `httpserver.NewProbeClient`, `auth.NewOIDCHTTPClient` and
  `diagnostics.newForwarder` in their designated files. Require explicit
  `Timeout`, `Transport` and `CheckRedirect`. Reject nonpositive constant timeouts
  and literal nil transports or redirect handlers.

Require callers of the generated API client to inject a client with
`api.WithHTTPClient`. During generation replace the generator's bare client fallback
with an error. Fail generation if the expected fallback changes or appears more
than once. Regenerate through `make -C backend generate`.

Static analysis cannot determine every runtime value or which implementation an
interface will dispatch to. Test negotiated TLS behavior and verify that a request
through the generated client reaches the injected transport.

## Enforcement and acceptance

1. Build the driver from source in `make -C backend architecture-check`. Run
   `go vet -vettool=<absolute-driver-path> ./...` alongside normal Go checks.
   Propagate compiler, package loading and analyzer failures.
2. Require the target in both backend `check-fast` and `check`. Verify the root
   targets, pre-commit hook, CI job and path filters reach the checks. Test removal
   of either prerequisite, the vet invocation and the CI entry.
3. Verify the analyzer inventory and use `analysistest` fixtures for renamed and
   dot imports, aliases, zero-value declarations, elided pointer literals, promoted
   fields, unrelated lookalikes and approved constructors.
4. Run the compiled driver on clean and invalid packages. Require a successful clean
   run and a diagnostic naming the expected rule and source location for each
   violation fixture. A crash or package loading failure cannot satisfy the test.
5. Run `make check-fast` and `make check`. Compare elapsed time and peak resident
   memory with fresh and populated Go build caches.
