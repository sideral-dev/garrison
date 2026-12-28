# deploy

## compose (local development and e2e only)

- `compose.yaml` is at the repo root. Config files for its services live in
  `deploy/compose/<service>/`.
- Must work with both `docker compose` and `podman compose`: plain Compose features only.
- Images: fully qualified, tag and digest. Check the age rule before bumping.
- Ports bind to `127.0.0.1` only.
- The e2e API (`backend-e2e`) serves pprof on its debug address, published on host port
  16060, for the goroutine leak check (`scripts/api-leak-check.sh`). No other service
  and no other environment publishes a debug port.
- The e2e API serves the release web build on its own origin, http://localhost:18080:
  `WEB_DIR=/web`, with `frontend/build/web-release` mounted. The build must exist before the API
  starts; it fails with `WEB_DIR "/web" has no index.html` otherwise. It relays the app's
  diagnostics to `otel-lgtm` and to `glitchtip` (project 1, the key of `glitchtip/provision.py`).
- `make api-fuzz` and `make load-test` need the API only. They start it with
  `E2E_WEB_DIR=` and `E2E_WEB_BUILD` set to an empty folder, so no web build has to
  exist; `make api-fuzz` also empties both relay targets (`E2E_DIAGNOSTICS_...`).
  `${NAME-default}` in `compose.yaml` is for these switches of the root Makefile only.
- Bind mounts are read-only and end in `:ro,z`. Services mount only the individual files
  they need from `deploy/compose/.generated/`, never the whole folder, and `ca.key` stays
  mode `0600` (`scripts/repo-policy-check.sh`). Other generated local-dev files mounted
  into non-root containers (such as `authelia` running as uid `65532`) stay mode `0644`
  so mounts work portably across Docker Desktop and rootless Podman.
- Generated secrets and certificates go to `deploy/compose/.generated/` through
  `scripts/dev-certs.sh`. Never commit them.
- Postgres roles come from `backend/db/bootstrap/roles.sql`, which runs only on a fresh
  volume. After changing it: `make reset && make up`.
- Authelia is the local OIDC provider at `https://authelia.localhost:9091`. Its state is in
  memory and resets on restart. Test users are in `authelia/users.yml`.
- Postgres has two roles: `garrison_migrate` owns the schema (and the isolated `migrations`
  schema for goose), `garrison_app` only reads and writes rows. Keep that split.
- Valkey user `garrison` has no pub/sub channels (`resetchannels`) and reaches only keys
  under `garrison:` with an explicit command allowlist (`TestValkeyACLsMatchAndHaveNoWildcards`).
  All three ACL files (`backend/db/bootstrap/valkey.acl`,
  `deploy/k8s/valkey/secret.example.yaml`, and `scripts/k8s-smoke.sh`) also define a
  ping-only `probe` ACL user for health probes, invoked with
  `env VALKEYCLI_AUTH= valkey-cli -h 127.0.0.1 --user probe -e ping` in `compose.yaml`
  and `deploy/k8s/valkey/statefulset.yaml` (so `valkey-cli` sends `AUTH probe ""` and
  exits non-zero on `NOAUTH`/`NOPERM`/`WRONGPASS`).
- Shell scripts (`scripts/`): never pass secrets as CLI arguments (use `\getenv`, stdin,
  config/env files, or `curl -K -`; `scripts/repo-policy-check.sh`), download and verify
  into a `mktemp` directory with `trap` cleanup before replacing an existing install,
  always set `--max-time` on `curl`, and pin external GitHub raw URLs by commit SHA or
  release tag rather than `/main/` (`scripts/repo-policy-check.sh`).

## k8s (example manifests, kustomize)

- `make k8s-check` must pass: kubeconform, kube-linter (all built-in checks minus the
  documented exclusions in `deploy/k8s/.kube-linter.yaml`), kubescape (NSA, MITRE) and
  Trivy. Exceptions live in `k8s/.kube-linter.yaml`,
  `k8s/kubescape-exceptions.json` and `k8s/.trivyignore.yaml`, each with a reason;
  adding one needs operator approval.
- Images come only from the registries in `k8s/trivy-data/trusted-registries.yaml`
  (Trivy KSV-0125 fails on any other). Adding a registry needs operator approval.
- `make k8s-smoke` deploys the example to a throwaway kind cluster. Run it after changing
  a workload. With a rootless container engine it cannot test user namespaces and says so.
- Every pod: `runAsNonRoot`, its own user ID between 10000 and 65535, seccomp
  `RuntimeDefault`, no privilege escalation, all capabilities dropped,
  `readOnlyRootFilesystem` (writable `emptyDir` volumes must set `sizeLimit`),
  `hostUsers: false`, `automountServiceAccountToken: false`, `enableServiceLinks: false`,
  its own ServiceAccount, CPU/memory/`ephemeral-storage` requests and limits, probes
  (`scripts/k8s-check.sh`).
- The namespace enforces Pod Security `restricted` pinned to the validated Kubernetes minor
  version. Never lower it.
- Network: default deny. Each workload gets a NetworkPolicy that allows exactly its
  clients and its destinations, by pod label and port.
- Every setting is an environment variable: a ConfigMap for plain values, a Secret for
  the rest (`TestNoSecretsInKubernetesConfigMap`). Migration credentials live in their own
  `Secret/garrison-api-migrate`, separate from runtime `Secret/garrison-api`
  (`scripts/k8s-check.sh`). `*.example.yaml` Secrets hold placeholders only, named
  `REPLACE_*`; one-time bootstrap admin credentials stay commented out so applying the
  example verbatim cannot create a live admin with a public password.
- `DIAGNOSTICS_TRACES_URL` and `OTEL_EXPORTER_OTLP_ENDPOINT` are commented out in the
  API's ConfigMap, and `DIAGNOSTICS_ERRORS_DSN` is commented out in its Secret (optional
  key), so the default deployment works without an OTel collector or GlitchTip/Sentry.
  `TRUSTED_PROXY_CIDRS` defaults to `""` (fail closed), and `ALLOW_INSECURE_DATASTORE_TLS`
  is commented out in the ConfigMap and enabled explicitly inside `scripts/k8s-smoke.sh`
  for the throwaway in-cluster smoke test.
- The web app runs as a separate distroless Deployment (`deploy/k8s/web/`, zero egress,
  `ghcr.io/sideral-dev/garrison/web`) behind the same `HTTPRoute` origin (`/` → `garrison-web`,
  `/v1/` → `garrison-api`), so cookies stay same-origin and `CORS_ALLOWED_ORIGINS` stays
  empty.
- Placeholder hosts are on `base-domain.invalid`. Images are pinned by digest; `garrison/api`
  and `garrison/web` are published to GHCR on GitHub Releases (signed with Cosign and
  attested with GitHub provenance and SBOMs) and auto-updated by Renovate once CI passes.
- A Postgres or Valkey change here is mirrored in `compose.yaml` and
  `backend/db/bootstrap/` (same roles, same ACL), and the other way round.
