# Plan: crash reporting

The app reports the errors nobody caught to GlitchTip, a self-hosted server that speaks
Sentry's protocol. A report is built by Sentry's Dart SDK, leaves the app only when the
signed-in person has opted in, and travels through the API.
`2026-12-19-flutter-frontend.md` section 6 describes where those errors are caught;
`2026-12-21-server-choice-and-diagnostics.md` section 3 describes the consent and the
relay; this plan covers what a report is and where it ends.

## 1. Decisions

| Topic | Decision |
|---|---|
| Server | GlitchTip, self-hosted. Locally it is part of `make up`, with its own Postgres |
| SDK | `package:sentry`, Sentry's pure Dart SDK, on all six platforms and both web compilers. It builds the report; it opens no connection |
| Not `sentry_flutter` | It loads a script from Sentry's CDN on the web, which the Content-Security-Policy forbids, and its Linux and Windows builds download native code at build time. What it adds (native crashes, reports kept while offline) can be added per platform later |
| Seam | `ErrorReporter` stays the one place uncaught errors end; it hands them to a `CrashReports`. `SentryCrashReports` is the only file that imports the SDK |
| Way out | The SDK's transport hands the envelope to `POST /v1/diagnostics/errors`. The API forwards it to the project named by its own `DIAGNOSTICS_ERRORS_DSN`. The app knows no DSN |
| Consent | Off until the signed-in person turns "Send diagnostics" on. Before that, and before sign-in, nothing leaves the app |
| Backend | The API reports its own errors through its logs and traces, as before |

## 2. What is sent

- The exception, its stack trace, where it was caught (tag `source`: `framework`,
  `platform`, `zone` or `command`), the release (`garrison@<version of pubspec.yaml>`),
  the environment (`debug` or `release`), the name and version of the operating system,
  and the SDK's own name and version.
- Nothing personal: no user, no IP address (`sendDefaultPii` off), no request URL, no
  host name, and no breadcrumbs, so neither log lines nor HTTP calls travel with an
  error. Nothing about the device beyond its operating system: the SDK's processor,
  memory, locale, time zone, screen and page-address details are removed.
  `beforeSend` removes these fields whatever the SDK's defaults become, and a test
  lists every field of the envelope.
- The API adds nothing about the person when it forwards: GlitchTip sees the API's
  address, not the device's.
- An exception's own text is sent. Code must not put user input into it (the same rule
  the backend has).
- No performance data and no sessions: traces go to OpenTelemetry, and GlitchTip has no
  sessions.
- Expected failures (`ApiError` in a `Failure`) are not reported: they are shown to the
  person, and the API's own telemetry has them.

Sending never disturbs the app: it is not awaited, and a report that cannot be sent is
logged on the device and dropped. Every error is written to the device's log, whether
or not it is sent.

## 3. App

- `AppConfig` reads `APP_VERSION`, which names the release.
- `main.dart` starts the reporter inside the error guard, before the first frame. The
  reporter exists from then on and drops what it is given until the gate opens.
- The SDK's integrations that capture errors on their own are removed, and `SENTRY_*`
  variables of the process environment change nothing: `ErrorReporter` is the only
  path, and the relay the only destination.

## 4. Local server

- `compose.yaml`: `glitchtip` (one process: web and worker) and `glitchtip-postgres`,
  images pinned by tag and digest, on `http://localhost:8010`.
- `make certs` generates GlitchTip's secret key, the password of its user and an API
  token into the git-ignored folder. `make up` runs
  `deploy/compose/glitchtip/provision.py` in the container: a user, the organization and
  project `garrison`, the DSN and the token. The DSN is the same on every machine, and
  the API of `make dev-backend` and of the e2e stack is configured with it.

## 5. Tests

| Level | Checks |
|---|---|
| Unit, app | The envelope the SDK builds for an error: the exception and its tag, and a list of every field, so nothing new leaves unnoticed. Nothing is handed over while the gate is closed. A failed send does not throw. `ErrorReporter` forwards every source |
| Integration, API | The relay against a stand-in target: taken, refused before opt-in, not configured, malformed, too large, target down or slow; the `dsn` rewritten; nothing about the person forwarded |
| Architecture | `package:sentry` is imported in one file; only the exporter and the crash reporter use the relay |
| End-to-end, in the app | On every platform the tests run on: an error before opting in does not leave the app; after opting in the relay accepts it |
| End-to-end, from outside | After the run, `scripts/e2e-crash-check.sh` asks GlitchTip's API for the issue of each platform |

## 6. Open points

- Production needs a GlitchTip instance and its DSN in the API's settings.
- Readable stack traces of release builds need their symbols uploaded
  (`glitchtip-cli dart-symbol-map upload`, source maps on the web): part of the release
  pipeline.
- Native crashes (the engine, a plugin) and reports made while offline are not captured.
- Errors before sign-in, and of people who have not opted in, stay on the device.
