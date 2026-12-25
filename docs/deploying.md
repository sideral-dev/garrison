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
