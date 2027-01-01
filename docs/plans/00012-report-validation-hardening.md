# Report Validation Hardening

Follow-up hardening, gate tightening, and documentation alignment across the API, Flutter
app, local Compose stack, Kubernetes example, and policy checks.

## Scope

### 1. Repository and Gate Hygiene
- Run `scripts/secrets-scan.sh` (full git history and working tree) inside root `make check`
  so `make check` and the pre-push hook match the repository security contract.
- Widen `scripts/repo-policy-check.sh`:
  - Detect `Status:`/`Date:` headers in `docs/plans/` regardless of case or leading
    Markdown heading/bold/list markers.
  - Reject `--pass` / `--password` CLI arguments in `compose.yaml`.
  - Reject `-u` / `--user` credentials (`user:pass`) in `scripts/*.sh`.
- Clear `GONOSUMDB` and `GOPRIVATE` in `tools.mk` (`go-tool` recipe) so Go tools are
  always verified against the public checksum database.
- Note `BENCHSTAT_VERSION` (`golang.org/x/perf`) as a Go team module in
  `scripts/go-deps-age.sh`.
- Mark `frontend/.config/dart_skills/**` as `linguist-generated=true` in `.gitattributes`.

### 2. Backend HTTP, Auth, and Config Hardening
- **`httpserver.ClientIP`**: keep the direct peer address separate from parsed
  `X-Forwarded-For` entries so an all-trusted or malformed chain returns the direct peer
  instead of an intermediate or attacker-supplied trusted address.
- **`httpserver.Run`**: apply the `max(opts.RequestTimeout, 15s)` floor to both
  `ReadTimeout` and the base of `WriteTimeout` (`+5s`), so callers leaving
  `RequestTimeout` at zero (such as `cmd/web`) do not receive an accidental 5s write timeout.
- **Auth rate-limit outage handling (`internal/feature/auth/service.go`)**: wrap Valkey
  errors from `limiter.Allow` as `api.ErrorCodeUnavailable` (503) instead of letting them
  surface as 500, and audit/count `"rate_limited"` only when
  `apierror.IsCode(err, api.ErrorCodeRateLimited)`.
- **OIDC audit completeness and cookie-mode validation (`internal/feature/auth/oidc.go`)**:
  - Audit `rate_limited` when `Start` or `Exchange` hits a rate limit.
  - Reject `codeChallenge` in `cookie` mode with `400 invalid_request` (`not_allowed`).
  - Audit `unknown_state` on `Complete` when the state record is missing/expired.
  - Audit `unknown_code` and `disabled` on `Exchange`.
- **`Config.ServedOverHTTPS()`**: rename `Config.SecureCookies()` to
  `Config.ServedOverHTTPS()` (session cookies remain `__Host-` with `Secure: true`
  unconditionally) and update the `PUBLIC_BASE_URL` `doc:` tag, regenerating
  `backend/.env.example`.
- **Architecture checks (`internal/app/architecture_test.go`)**:
  - Remove the `internal/feature/user/` exemption in
    `TestAccountMutationsRevokeSessions`.
  - Assert all three Valkey ACL files define `user probe on nopass -@all +ping` and omit
    `+scan` and `+mget` for `user garrison`.
  - Add `TestPostgresBootstrapScriptsMatch` comparing normalized SQL statements between
    `backend/db/bootstrap/roles.sql` and `deploy/k8s/postgres/configmap.yaml`.
- **Test SQL cleanup**: replace `now()` in `TestDisabledUserIsRefusedOnProtectedRoutes`
  (`internal/app/app_test.go`) with `h.clock.Now()`.

### 3. Datastore Bootstrap and Container Hardening
- **Valkey ACLs** (`backend/db/bootstrap/valkey.acl`,
  `deploy/k8s/valkey/secret.example.yaml`, `scripts/k8s-smoke.sh`):
  - Define `user probe on nopass -@all +ping` in `backend/db/bootstrap/valkey.acl` for
    parity with Kubernetes.
  - Remove `+mget`, `+exists`, and `+scan` from `user garrison` across all three files.
  - Update `compose.yaml` and `deploy/k8s/valkey/statefulset.yaml` Valkey probes to use
    `env VALKEYCLI_AUTH= valkey-cli -h 127.0.0.1 --user probe -e ping` so `valkey-cli`
    authenticates as the `nopass` `probe` user and exits non-zero on
    `NOAUTH`/`NOPERM`/`WRONGPASS`.
  - Add a comment on `authelia` in `compose.yaml` noting it relies on the image's built-in
    `HEALTHCHECK`.
  - Add `testenv.ValkeyKeys` backed by a test-only `test_inspector` ACL user appended inside
    `startValkey()` so `oidc_redirect_test.go` can inspect keys without granting `+scan` to
    the application user, and switch `ratelimit_test.go` / `auth_test.go` negative lookups
    to `GET`.
- **Postgres bootstrap parity**: add `REVOKE ALL ON SCHEMA migrations FROM PUBLIC;` and
  scope `ALTER ROLE ... SET search_path = public;` with `IN DATABASE garrison` in
  `backend/db/bootstrap/roles.sql`.
- **Kubernetes ConfigMap defaults** (`deploy/k8s/backend/configmap.yaml` and
  `scripts/k8s-smoke.sh`):
  - Default `TRUSTED_PROXY_CIDRS` to `""` (fail closed until set to the gateway CIDR).
  - Comment out `ALLOW_INSECURE_DATASTORE_TLS` by default and enable it explicitly inside
    the throwaway `scripts/k8s-smoke.sh` overlay.

### 4. Frontend OIDC Boundary Typing
- Change `SingleSignOnRefused` in `frontend/lib/data/services/single_sign_on.dart` to carry
  a typed `ErrorCode` parsed at `readCallback` via `ErrorCode.tryParse`, falling back to
  `ErrorCode.oidcFailed` so untrusted query text never enters the domain layer.

### 5. Documentation Alignment
- Align root `AGENTS.md`, `backend/AGENTS.md`, `frontend/AGENTS.md`, `deploy/AGENTS.md`,
  and `docs/engineering.md` with actual enforcement, layout, limits, exceptions, and
  deliberate performance tradeoffs (fixed-window 2× boundary burst, coalesced OIDC
  discovery with `context.WithoutCancel`, and bounded 3× JSON decoding).
