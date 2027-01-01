# Release pipeline, separate web container, and optional telemetry

## Goal

Publish signed, attested multi-arch container images for the API (`ghcr.io/<owner>/garrison/api`)
and the web app (`ghcr.io/<owner>/garrison/web`) together with Flutter client builds whenever a
GitHub Release is published. Keep the web app separate from the API in Kubernetes behind one
origin, make telemetry and crash reporting optional by default in the Kubernetes example, and
have Renovate auto-merge updates to the project's own container images once CI passes.

## Design

### 1. Separate distroless web container (`ghcr.io/<owner>/garrison/web`)

- `backend/cmd/web` is a small static file server that reuses `internal/platform/webfiles`,
  `internal/platform/httpserver`, and `internal/platform/config` (`config.Web` / `config.LoadWeb`).
  - Subcommands: `web serve`, `web healthcheck`, `web version`.
  - Serves `GET /healthz` (`200 {"status":"ok"}`) for probes and delegates every other request to
    `webfiles.Handler` (COOP/COEP cross-origin isolation, `frame-ancestors 'none'`, HSTS when
    `WEB_HTTPS=true`, immutable caching for content-hashed Flutter assets, `no-cache` for
    entrypoints and fonts, pre-compressed `.gz` serving, and SPA fallback to `index.html`).
  - Settings: `HTTP_ADDR` (`:8080`), `WEB_DIR` (`/web`), `WEB_HTTPS` (`true`), `LOG_LEVEL`
    (`info`), `HTTP_SHUTDOWN_TIMEOUT` (`20s`). Needs no database, Valkey, OIDC, or secrets.
- `frontend/Dockerfile` builds `backend/cmd/web` with native Go cross-compilation
  (`FROM --platform=$BUILDPLATFORM golang:...`, `GOOS=$TARGETOS GOARCH=$TARGETARCH`,
  `CGO_ENABLED=0`) and copies the binary and `frontend/build/web-release` into
  `gcr.io/distroless/static-debian13:nonroot` (uid `65532`, no shell, read-only root filesystem,
  OCI image labels with dynamic `REPO_URL`, `VERSION`, `REVISION`).
- `frontend/Makefile` gains `image` (`localhost/garrison-web:dev`) and `image-scan` (Trivy
  HIGH/CRITICAL gate + CycloneDX SBOM `frontend/reports/garrison-web.sbom.cdx.json`).
- `.dockerignore` admits `frontend/build/web-release/` alongside `backend/`.

### 2. Kubernetes example (`deploy/k8s/`)

- Add `deploy/k8s/web/`:
  - `serviceaccount.yaml`, `deployment.yaml` (`ghcr.io/gjpin/garrison/web:0.1.0@sha256:...`,
    two replicas, Pod Security `restricted`, `hostUsers: false`, `readOnlyRootFilesystem: true`,
    uid `65532`, `/healthz` probes, `ephemeral-storage` requests/limits, anti-affinity),
    `service.yaml`, `poddisruptionbudget.yaml`, and `networkpolicy.yaml` (ingress from
    `gateway-system` only; zero egress).
- Update `deploy/k8s/backend/httproute.yaml` so one origin routes `/v1/` to `garrison-api` and
  `/` to `garrison-web`, preserving same-origin cookies and empty `CORS_ALLOWED_ORIGINS`.
- Telemetry and crash reporting are optional by default:
  - Comment out `DIAGNOSTICS_TRACES_URL` and `OTEL_EXPORTER_OTLP_ENDPOINT` in
    `deploy/k8s/backend/configmap.yaml`, and comment out `DIAGNOSTICS_ERRORS_DSN` in
    `deploy/k8s/backend/secret.example.yaml`, with comments explaining how to enable them.
  - Because empty targets disable both relays and OTLP export cleanly in `backend/`, a cluster
    without GlitchTip/Sentry or an OTel collector works out of the box with no errors.
- `scripts/k8s-smoke.sh` loads both `localhost/garrison-api:dev` and `localhost/garrison-web:dev`
  into `kind` and verifies that `garrison-postgres`, `garrison-valkey`, `garrison-api`, and
  `garrison-web` all become ready and answer probes.

### 3. Release workflow (`.github/workflows/release.yml`)

- Triggers on `release: types: [published]` (and `workflow_dispatch` for manual dry-runs; pushes
  to `main` never publish images).
- Derives the GHCR owner and OCI `org.opencontainers.image.source` dynamically from
  `github.repository_owner` and `github.repository` so forks publish to their own registry.
- **Container images (`api-image`, `web-image`)**:
  - Scan with Trivy (`make -C backend image-scan` / `make -C frontend image-scan`) before
    pushing.
  - Build and push multi-arch (`linux/amd64`, `linux/arm64`) to
    `ghcr.io/<owner>/garrison/api` and `ghcr.io/<owner>/garrison/web` tagged `<version>` and
    `sha-<short>` (never `latest`).
  - Sign each pushed digest keylessly with Cosign (`sigstore/cosign-installer` pinned by commit
    SHA, Sigstore Fulcio + Rekor via `id-token: write`).
  - Attach GitHub SLSA Build Provenance (`actions/attest-build-provenance`) and CycloneDX SBOM
    (`actions/attest-sbom`) directly to each GHCR image digest (`push-to-registry: true`).
- **Flutter client builds**:
  - Web: release bundle (`garrison-web-<version>.tar.gz`, shared with `web-image`).
  - Android: split release APKs + `.aab`, signed when `GARRISON_ANDROID_KEYSTORE_*` secrets are
    configured and falling back to the debug key otherwise.
  - Linux (`ubuntu-24.04`), Windows (`windows-2025`), macOS (`macos-15`): release bundles
    archived per platform; iOS (`macos-15`) runs `--release --no-codesign` to verify compilation
    until store signing is configured.
- **GitHub Release publication (`publish-release`)**:
  - Downloads all build archives and image SBOMs, writes `SHA256SUMS.txt`, generates GitHub
    build provenance attestations for all release files, and uploads them with `gh release upload`.
- Every GitHub Action is pinned by commit SHA and verified with `actionlint` and `zizmor`.

### 4. Renovate auto-merge for project images

- Re-enable `ghcr.io/gjpin/garrison/**` in `renovate.json` with `minimumReleaseAge: "0 days"`,
  grouped under `"garrison container images"`, with `automerge: true` and `automergeType: "pr"`
  so image digest updates in `deploy/k8s/` merge automatically once CI (`k8s-check`, `k8s-smoke`)
  passes.

### 5. Local script fixes

- `scripts/install-chrome.sh` writes a relocatable `.bin/chrome` wrapper using `dirname "$0"` so
  moving or renaming the repository does not break `make e2e`.
- `scripts/doctor.sh` checks `webkit2gtk-4.1` and `libsoup-3.0` alongside `gtk+-3.0` and
  `libsecret-1` on Linux.

## App ID

`dev.sideral.garrison` remains the upstream project's reverse-domain application identifier
(RFC 8252 section 7.1). Self-hosters do not need to rebuild the apps to connect to their own
server; only forks publishing a rebranded app change the bundle ID.
