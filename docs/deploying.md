# Deploying

How to build, configure, and deploy **garrison** containers, Kubernetes manifests, OIDC
sign-in, web assets, and optional telemetry. For publishing GitHub Releases, see
[docs/releasing.md](releasing.md).

## Container images

- `make image-scan` builds `localhost/garrison-api:dev` (static distroless, non-root,
  read-only), scans it with Trivy, and writes its CycloneDX SBOM to `backend/reports/`.
- `make image-scan-web` builds and scans `localhost/garrison-web:dev` and writes its
  CycloneDX SBOM to `frontend/reports/`.

## Kubernetes

`deploy/k8s/` is a hardened Kustomize example (Pod Security `restricted`, default-deny
network policies, user namespaces) running `garrison-api` and `garrison-web` as separate
deployments behind one `HTTPRoute` origin (`/` → web, `/v1/` → API), so cookies stay
same-origin and `CORS_ALLOWED_ORIGINS` stays empty.

- `make k8s-check` validates and lints the manifests (`kubeconform`, `kube-linter`,
  `kubescape`, `Trivy`).
- `make k8s-smoke` deploys the example to a throwaway `kind` cluster and checks readiness.
- Replace the `base-domain.invalid` hostnames and `*.example.yaml` Secrets in your own
  overlay.
- Renovate automatically opens and auto-merges image digest updates after each release
  once CI passes.

## Configuration and limits

- Every API setting is an environment variable; [backend/.env.example](../backend/.env.example)
  lists them.
- The API accepts request lines and headers up to 256 KiB and request bodies up to
  32 KiB by default (256 KiB for the diagnostics relays). Diagnostics trace requests are
  read up to 1 MiB before validation so contract violations return `400` rather than
  `413`. A proxy in front of the API applies its own limits.

## Sign-in and custom app IDs

Sign-in supports username and password, single sign-on (OIDC), or both, switched by
environment variables.

- The identity provider needs one redirect URI:
  `<PUBLIC_BASE_URL>/v1/auth/oidc/callback`.
- Native apps receive their answer from the API at
  `<OIDC_NATIVE_REDIRECT_SCHEME>:/auth/callback` (default
  `dev.sideral.garrison:/auth/callback`) or on the loopback interface; neither is
  registered at the provider.
- Forks or custom-signed builds can override `APP_ID` and `AUTH_CALLBACK_SCHEME` in
  `frontend/Makefile` (or via GitHub repository variables `GARRISON_APP_ID` and
  `GARRISON_AUTH_CALLBACK_SCHEME` in the release workflow) and match
  `OIDC_NATIVE_REDIRECT_SCHEME` on the API when hosting their own server.

## Web build

`make -C frontend build-web` writes `frontend/build/web-release`, a single build that
works for any server:

- WebAssembly with a JavaScript fallback.
- A strict same-origin Content-Security-Policy.
- Content-hashed filenames for immutable caching.
- Precompressed `.gz` copies next to compressible assets.
- Self-hosted fallback fonts (about 35 MB) for scripts beyond Latin, Greek, and
  Cyrillic; browsers fetch one only when text needs it.

The standalone `garrison-web` image serves the bundle with the required framing,
cross-origin isolation, and caching headers. The API can also serve a mounted folder
directly via `WEB_DIR`.

## Telemetry and crash reporting

Telemetry and crash reporting are off by default (no OTel collector or GlitchTip/Sentry
is required to deploy). To enable them, set `OTEL_EXPORTER_OTLP_ENDPOINT`,
`DIAGNOSTICS_TRACES_URL`, and/or `DIAGNOSTICS_ERRORS_DSN` on the API. The app holds none
of these endpoints and only sends diagnostics after a signed-in user opts in.

## TLS and post-quantum encryption

Garrison targets Chrome's hybrid post-quantum TLS 1.3 key exchange — **`X25519MLKEM768`**
(RFC 10024 / NIST FIPS 203 `ML-KEM-768` combined with `X25519`) — to protect traffic
against "harvest-now, decrypt-later" attacks while preserving classical security:

- **API outbound clients (Go):** OIDC, diagnostics relays, PostgreSQL (`sslmode != disable`),
  and Valkey (`rediss://`) require **TLS 1.3** and use Go's default key-exchange order
  (`X25519MLKEM768` first, with classical TLS 1.3 fallback for peers that do not yet
  advertise ML-KEM). OpenTelemetry OTLP/HTTP exporters inherit the same Go defaults. To
  reject any classical-only outbound TLS key exchange across the Go process, set
  `GODEBUG=tlskex=pq`.
- **Web and native apps:** Web browsers negotiate `X25519MLKEM768` natively. Native builds
  (Android, iOS, macOS, Linux, Windows) require **TLS 1.3** on `dart:io` `HttpClient`,
  whose vendored BoringSSL sends `X25519MLKEM768` first with an initial key share.
- **Edge Gateway / reverse proxy (required for inbound user traffic):** `garrison-api` and
  `garrison-web` speak plaintext HTTP/1.1 + h2c behind your Gateway or reverse proxy.
  Configure the `https` listener for **TLS 1.3** with `X25519MLKEM768` enabled (supported
  by modern Envoy Gateway / Cilium, NGINX built with OpenSSL 3.5+, Caddy built with Go
  1.24+, and major CDNs) and a certificate chain anchored to a P-384 or RSA CA (avoiding
  ECDSA P-256 issuing CAs ahead of Chrome's March 2027 deprecation).
- **PostgreSQL (18/19 with OpenSSL 3.5+):**
  ```ini
  ssl = on
  ssl_min_protocol_version = 'TLSv1.3'
  ssl_groups = 'X25519MLKEM768:X25519'
  ```
  Connect with `sslmode=verify-full` (and optionally `sslnegotiation=direct` on
  PostgreSQL 17+ to skip the STARTTLS round trip).
- **Valkey (9.2.2+ with OpenSSL 3.5+):**
  ```text
  tls-protocols "TLSv1.3"
  tls-groups X25519MLKEM768:X25519
  ```
  Connect with `rediss://`.
- **Verifying negotiation (OpenSSL 3.5+):**
  ```sh
  # Edge Gateway / HTTPS
  openssl s_client -connect garrison.example.com:443 -tls1_3 -groups X25519MLKEM768 -brief </dev/null
  # PostgreSQL
  openssl s_client -connect db.example.com:5432 -starttls postgres -tls1_3 -groups X25519MLKEM768 -brief </dev/null
  # Valkey
  openssl s_client -connect valkey.example.com:6379 -tls1_3 -groups X25519MLKEM768 -brief </dev/null
  ```
  Confirm the output reports `Protocol version: TLSv1.3` and
  `Negotiated TLS1.3 group: X25519MLKEM768`.
