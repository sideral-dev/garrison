# garrison

A Go API and one Flutter app for iOS, Android, web, macOS, Windows and Linux.

| Part | Stack |
|---|---|
| API (`backend/`) | Go, `net/http`, OpenAPI-generated server, Postgres (`pgx`, `sqlc`, `goose`), Valkey, OpenTelemetry |
| App (`frontend/`) | Flutter, Material 3, `go_router`, `provider`, `package:http`, ARB translations (English, European Portuguese) |
| Contract (`api/openapi.yaml`) | OpenAPI; the Go server and Dart client models are generated from it |
| Local services | Postgres, Valkey, Authelia (OIDC), Grafana (traces, logs, metrics), GlitchTip (opt-in crash reports) |

- **Server-agnostic builds**: the web app talks to the origin it was loaded from; native apps ask for the server address on first launch.
- **Flexible sign-in**: username/password, OIDC single sign-on, or both; `HttpOnly` cookies on web and OS keystore tokens elsewhere.
- **Privacy-first diagnostics**: traces and crash reports are off until a signed-in user opts in, and always flow through the API.

## Quick start

Run `make doctor` first to check prerequisites (the Flutter SDK is installed by `make setup`).

```sh
make setup        # pinned tools, dependencies, git hooks
make up           # Postgres, Valkey, Authelia, Grafana, GlitchTip
make dev-backend  # API on http://localhost:8080
make dev-web      # app in Chrome (another terminal)
```

Local accounts: `admin` (password) and `alice`/`bob` (OIDC via Authelia), password
`garrison-dev-password`. Grafana: http://localhost:3000. GlitchTip: http://localhost:8010
(`dev@garrison.invalid`, password in `deploy/compose/.generated/glitchtip-password`).

## Documentation

- [Contributing](CONTRIBUTING.md) — pull requests, Conventional Commits, local verification
- [Development](docs/development.md) — prerequisites, common commands, coding-agent tooling
- [Engineering Guide](docs/engineering.md) — architecture, conventions, testing gates, security, supply chain
- [Deploying](docs/deploying.md) — containers, Kubernetes, configuration, OIDC, web build, telemetry
- [Releasing](docs/releasing.md) — GitHub setup, multi-arch images, signing, release artifacts
- [Plans](docs/plans/) — agreed design plans
- [AGENTS.md](AGENTS.md) — rules for people and coding agents

Not set up yet: app store submissions (App Store, Google Play), Apple/Windows release
code signing & notarization, a production GlitchTip deployment.
