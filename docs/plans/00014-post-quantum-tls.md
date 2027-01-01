# Post-Quantum TLS (`X25519MLKEM768`)

Ensure garrison uses Chrome's hybrid post-quantum TLS 1.3 key exchange (`X25519MLKEM768`,
RFC 10024 / NIST FIPS 203 + X25519) across every TLS boundary it controls, prevent silent
downgrades to TLS 1.2 or classical-only key exchange, verify both Go and Dart/Flutter
runtimes with automated tests, and document edge and datastore TLS configuration for
production deployments.

## Design

### 1. Cryptographic Target and Scope
- **Hybrid key exchange (`X25519MLKEM768`, IANA `0x11EC`):** Combines classical `X25519`
  ECDHE with post-quantum `ML-KEM-768` over **TLS 1.3** to protect confidentiality against
  "harvest-now, decrypt-later" attacks while preserving classical security.
- **TLS 1.3 minimum on controlled clients:** Because `X25519MLKEM768` is TLS 1.3 only,
  garrison's Go outbound TLS configs and native Flutter `dart:io` HTTP client set their
  minimum protocol version to **TLS 1.3**, eliminating silent TLS 1.2 downgrades while
  keeping classical TLS 1.3 fallback (`X25519`, `P-384`, `P-256`) for peers that have not
  enabled ML-KEM yet.
- **Strict fail-closed PQ mode:** Operators who control every peer and want Go to reject
  classical-only TLS 1.3 key exchanges can set `GODEBUG=tlskex=pq` (Go 1.27+).
- **Gateway-terminated inbound TLS:** `cmd/api` and `cmd/web` remain plaintext HTTP/1.1 +
  h2c behind the Kubernetes Gateway or reverse proxy. Production edge TLS 1.3 +
  `X25519MLKEM768` configuration (along with PostgreSQL 18/19 and Valkey 9.2.2+ server
  settings and `openssl s_client` verification commands) is documented in
  `docs/deploying.md` and referenced from `deploy/k8s/backend/httproute.yaml`.
- **Non-TLS cryptography:** Password hashing (`argon2id` 256-bit key), 256-bit session
  tokens hashed with `SHA-256`, 256-bit PKCE (`S256`), and SHA-256 supply-chain checksums
  are symmetric/hash-based and already maintain at least 128-bit post-quantum security.

### 2. Backend Go TLS Policy and Guardrails (`backend/`)
- **Shared helper (`internal/platform/tlsconfig`):**
  - `Client() *tls.Config` returns a client `*tls.Config` with `MinVersion: tls.VersionTLS13`
    and `CurvePreferences: nil` so Go 1.27's default preference order applies
    (`X25519MLKEM768` first, then `SecP256r1MLKEM768`, `SecP384r1MLKEM1024`, and classical
    TLS 1.3 curves).
  - `HardenClient(cfg *tls.Config)` applies the same policy (`MinVersion: tls.VersionTLS13`,
    `CurvePreferences: nil`) in place to a non-nil driver-constructed `*tls.Config`
    without altering `ServerName`, `RootCAs`, `Certificates`, `VerifyPeerCertificate`, or
    `NextProtos`.
- **Call sites:**
  - `internal/feature/auth/oidc.go` (`NewOIDCHTTPClient`): use `tlsconfig.Client()`.
  - `internal/feature/diagnostics/forward.go` (`newForwarder`): attach `tlsconfig.Client()`
    to `http.Transport.TLSClientConfig`.
  - `internal/platform/httpserver/probe.go` (`NewProbeClient`): attach `tlsconfig.Client()`
    to `http.Transport.TLSClientConfig` so every constructed transport carries the policy.
  - `internal/platform/postgres/postgres.go` (`Open`) and `migrate.go` (`Migrate`): apply
    `tlsconfig.HardenClient` to the primary `TLSConfig` and every `FallbackConfig.TLSConfig`.
  - `internal/platform/valkey/valkey.go` (`Open`): apply `tlsconfig.HardenClient` to
    `opts.TLSConfig`.
  - `internal/platform/telemetry/telemetry.go`: leave OTLP/HTTP exporter TLS config to the
    OpenTelemetry SDK so `OTEL_EXPORTER_OTLP_*CERTIFICATE` environment variables continue
    to work unmodified; Go 1.27 defaults negotiate `X25519MLKEM768` first, and
    `GODEBUG=tlskex=pq` applies globally when strict enforcement is desired.
- **Tests:**
  - Unit tests in `internal/platform/tlsconfig`, `internal/feature/auth`,
    `internal/feature/diagnostics`, `internal/platform/postgres`, and
    `internal/platform/valkey` verify TLS 1.3 + `tls.X25519MLKEM768` negotiation against an
    in-process TLS server and rejection of TLS 1.2-only servers.
- **Architecture checks (`internal/app/architecture_test.go`):**
  - `TestTLSConfigUsesSharedPolicy`: forbids constructing `&tls.Config{...}` literals in
    non-test Go files outside `internal/platform/tlsconfig/`, forbids setting
    `CurvePreferences` outside `internal/platform/tlsconfig/`, and forbids `tlsmlkem=0`
    in Dockerfiles, Compose, and Kubernetes manifests.

### 3. Frontend Flutter / Dart TLS Policy and Verification (`frontend/`)
- **Web (`http_client_web.dart`):** Continues using `BrowserClient` (`fetch`), inheriting
  the browser's `X25519MLKEM768` TLS 1.3 stack.
- **Native (`http_client_io.dart`):** Construct `IOClient` from a `dart:io` `HttpClient`
  configured with a `SecurityContext(withTrustedRoots: true)` whose
  `minimumTlsProtocolVersion` is set to `TlsProtocolVersion.tls1_3`. Dart 3.14's vendored
  BoringSSL defaults to `[X25519MLKEM768, X25519, SECP256R1, SECP384R1]` without overriding
  supported groups, matching Chrome's hybrid combination across Android, iOS, macOS, Linux,
  and Windows without extra native dependencies or breaking `followRedirects = false`.
- **Tests:**
  - In `frontend/test/data/services/platform/http_client_io_test.dart`: capture the real
    TLS `ClientHello` wire record emitted by `createApiHttpClient()` against a local TCP
    listener and assert `supported_versions` contains only TLS 1.3 (`0x0304`, no TLS 1.2),
    `supported_groups` lists `X25519MLKEM768` (`0x11EC`) first, and `key_share` includes
    the 1,216-byte `X25519MLKEM768` initial key share. This catches any future
    Dart/Flutter BoringSSL regression automatically in `make check-fast` and `make check`.
  - In `frontend/test/architecture_test.dart`: confine direct `HttpClient` / `IOClient` /
    `SecurityContext` / `http.Client` construction in `lib/` to
    `data/services/platform/http_client_io.dart` so no other code bypasses the TLS 1.3
    floor.

### 4. Local Dev Certs, Manifests, and Documentation
- **Local dev CA (`scripts/dev-certs.sh`):** Upgrade the generated local dev CA and Authelia
  server certificate keys from ECDSA `P-256` to `P-384`, aligning with Chrome's March 2027
  P-256 CA deprecation and Go 1.27's `no256ecc` policy.
- **Manifests and docs:**
  - Annotate `deploy/k8s/backend/httproute.yaml` with the Gateway TLS 1.3 + `X25519MLKEM768`
    expectation.
  - Add a TLS & Post-Quantum Encryption section to `docs/deploying.md` covering Kubernetes
    Gateways / reverse proxies, PostgreSQL 18/19 (`ssl_min_protocol_version`, `ssl_groups`,
    `sslnegotiation=direct`), Valkey 9.2.2+ (`tls-protocols`, `tls-groups`), optional
    `GODEBUG=tlskex=pq`, and `openssl s_client` verification commands.
  - Update `docs/engineering.md`, root `AGENTS.md`, `backend/AGENTS.md`, and
    `frontend/AGENTS.md` to record the new TLS policy and automated checks.

## Verification
- See each new unit, handshake, and architecture test fail without the corresponding change
  and pass with it.
- Check every changed Go file against `make -C backend modern-go`.
- Run `make check-fast`, `make check`, and `make e2e` (with regenerated P-384 dev certs via
  `FORCE=1 make certs`).
