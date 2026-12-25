# Development

Prerequisites, day-to-day commands, and coding-agent tooling for working on **garrison**.
For architecture, conventions, security, and quality gates, see
[docs/engineering.md](engineering.md).

## Prerequisites

Required on every machine:

- `git`, Go, `make`, `openssl`, `jq`, `curl`, `unzip`
- Docker or Podman (with Compose)

The Flutter SDK is installed into `.bin/` by `make setup`, pinned; no system Flutter or
Dart installation is needed.

Optional, by platform:

- **Android**: JDK 17 and the Android SDK.
- **macOS and iOS**: Xcode.
- **Linux desktop**: development files of GTK 3, libsecret, WebKitGTK 4.1 and libsoup 3
  (running the Linux app needs those four libraries too).

Run `make doctor` to verify prerequisites and see what is missing.

## Quick start

```sh
make setup        # pinned tools (the Flutter SDK among them), dependencies, git hooks
make up           # Postgres, Valkey, Authelia, Grafana, GlitchTip
make dev-backend  # API on http://localhost:8080
make dev-web      # app in Chrome (another terminal)
```

Local accounts: `admin` (password sign-in) and `alice` or `bob` (single sign-on through
Authelia), all with the password `garrison-dev-password`.

Local dashboards:

- Grafana: http://localhost:3000 (traces, logs, metrics)
- GlitchTip: http://localhost:8010 (`dev@garrison.invalid`, password in
  `deploy/compose/.generated/glitchtip-password`)

## Common commands

| Command | Does |
|---|---|
| `make check-fast` | Generated code, lint, dead code and unit tests, in seconds. The pre-commit hook runs it for the parts a commit touches |
| `make check` | Every gate that needs no running stack; must pass before a change is done. The pre-push hook runs it. CI adds `make e2e`, `make api-fuzz`, `make load-test`, `make image-scan`, `make k8s-smoke`, an Android build, the benchmark comparison on pull requests and a scan of the git history for secrets |
| `make e2e` | The app in Chrome (compiled to JavaScript and to WebAssembly) and the release web build with single sign-on, served by the API of a fresh stack |
| `make api-fuzz` | Generates requests from the spec and fails on any 5xx or contract violation |
| `make load-test` | Runs k6 against the API at a constant arrival rate and fails past the latency budgets in the Makefile |
| `make -C frontend perf-device` / `perf-desktop` | Start-up and frame times of the app on Android / Linux, against the budgets in the Makefile |
| `make -C backend bench-compare` | Tells whether a change made the API slower or allocate more than the base it started from |
| `make trace ID=<trace id>` | Spans and logs of one request (every error response carries its trace ID) |
| `make help` | Every target |

## Rules and coding-agent tooling

- Rules for people and coding agents: [AGENTS.md](../AGENTS.md) and the `AGENTS.md` in
  each subdirectory (`api/`, `backend/`, `frontend/`, `deploy/`).
- Step-by-step procedures (add an endpoint, a migration, a screen, a component; debug a
  failure; write modern Go): `.agents/skills/`.
- Official Flutter, Dart, and package skills: `frontend/.agents/skills/`.
- `.mcp.json` starts the pinned Dart and Flutter MCP server from `.bin/`.
- Agreed design plans: `docs/plans/`.
