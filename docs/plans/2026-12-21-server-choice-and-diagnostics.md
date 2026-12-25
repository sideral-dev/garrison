# Server choice and diagnostics consent

garrison is self-hosted: one build of the app must work with any server, and the app must
send nothing about its use unless the person signed in has said yes. This plan changes
`2026-12-19-flutter-frontend.md` (configuration, telemetry) and
`2026-12-21-crash-reporting.md` (where reports go).

## 1. Which server the app talks to

No address of a server is compiled into a release build.

### Web

- The web app talks to the origin it was loaded from. The API and the web build are
  served from one origin: no CORS, the session cookie is first-party, and the
  Content-Security-Policy allows connections to `'self'` only.
- The API serves the web build itself when `WEB_DIR` names its folder (section 2). An
  operator may instead put the API and a static host behind one origin; then `WEB_DIR`
  stays empty.
- Development and the end-to-end tests run a debug build that Flutter's tools serve on
  their own port. Only a non-release web build reads `--dart-define=API_URL`, and the
  API's `CORS_ALLOWED_ORIGINS` exists for that case. A release web build that is given
  `API_URL` does not start (`AppConfig`).
- Single sign-on on the web returns to the origin the app was loaded from; the API
  accepts its own origin (`PUBLIC_BASE_URL`) as that address, next to the origins of
  `CORS_ALLOWED_ORIGINS`.

### Android, iOS, macOS, Linux, Windows

- On first launch the app shows the server screen: one field for the server's address.
  The address is checked in two steps:
  1. Form (`parseServerUrl`): `https`, a host, no user, query or fragment; a path is
     kept (a server behind a path prefix), trailing slashes are dropped; text without a
     scheme gets `https://`. `http` is accepted only for this machine (`localhost`,
     `127.0.0.1`, `::1`, and `10.0.2.2`, the host as the Android emulator sees it), and
     only in a build that is not a release. A host name outside ASCII, a port outside
     1 to 65535, a backslash or a space inside the address is refused.
  2. The server: `GET /v1/auth/methods` must answer as the contract says. Anything else
     is "no garrison server answers at this address".
- The chosen server is kept in the preferences (`ServerStore`); it is not a secret.
- The sign-in screen names the server and offers "Change server". Changing it ends the
  local session (the token is deleted) and returns to the server screen. A signed-in
  person signs out first.
- A server that has moved must not lock the app: the screens that report that the
  server does not answer (at start-up, and when the sign-in methods cannot be loaded)
  offer "Change server" too.
- `--dart-define=API_URL` is optional: a build made for one server starts with it
  chosen. Development and the end-to-end tests use it. One end-to-end test starts
  without it and goes through the server screen.
- The API client follows no redirect. An API never redirects, so a redirect means a
  wrong address, a captive portal or a proxy, and the session token must not travel on.
  It is reported like any other answer that is not the API's. In a browser the request
  fails instead (`fetch` is told to treat a redirect as an error), which reads as "the
  server cannot be reached".

### In the code

- `ServerRepository` (a `ChangeNotifier`) holds the state: loading, none, or chosen.
  On the web it is chosen from the start. It is the only reader and writer of
  `ServerStore`.
- `ApiClient` and the single sign-on services ask it for the base URL at call time.
- The router sends everybody to `/server` while no server is chosen, and away from it
  once one is. The session is restored only when a server is known; choosing another
  one forgets the cached sign-in methods.

## 2. The API serves the web build

- `WEB_DIR` (empty by default): the folder `make -C frontend build-web` writes,
  `frontend/build/web-release`. The release build has a folder of its own because
  Flutter's test and run commands compile into `build/web` and would replace it under
  a running server.
- `GET` and `HEAD` requests for paths outside `/v1/`, `/healthz` and `/readyz` are
  answered from that folder, through an `os.Root`, so nothing outside it can be read.
  A path that names no file gets `index.html` (the app's routes), except a path with a
  file extension, which is a 404.
- Headers on these answers:
  - `Content-Security-Policy: frame-ancestors 'none'`: the policy for resources travels
    inside `index.html` as a `<meta>` tag written by the build (`tool/web_csp.dart`,
    `connect-src 'self'`); a `<meta>` tag cannot forbid framing, so the server adds it.
  - `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Embedder-Policy:
    require-corp`, `Cross-Origin-Resource-Policy: same-origin`: the page is cross-origin
    isolated, which Flutter's multi-threaded WebAssembly renderer needs.
  - `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, and
    `Strict-Transport-Security` when `PUBLIC_BASE_URL` is `https`, as the API sets them.
  - `Cache-Control`: `no-cache` for `index.html`, `flutter_bootstrap.js` and every other
    file whose name carries no content hash; `public, max-age=31536000, immutable` for
    files the build named by their content (`--web-content-hash`): a name whose last
    part before the extension is eight hexadecimal digits.
- The type of a file comes from the server's own table of extensions, never from its
  content. Conditional and range requests work.
- The build writes a `.gz` file next to each compressible file; the server sends it to
  a client that accepts gzip, with `Vary: Accept-Encoding`.
- The rate limit, the request log and the trace of API requests do not apply to static
  files, except that a failed read is logged.
- The API does not start when `WEB_DIR` is set and holds no `index.html`.
- The container image holds the API only. The local end-to-end stack mounts the build,
  so `make e2e` builds the web app before it starts the stack; `make api-fuzz` and
  `make load-test` start the API without it.

## 3. Diagnostics: off until the person opts in

"Diagnostics" are the app's traces and the reports of its uncaught errors. Both are
off until the signed-in person turns them on, and both travel through the API: the app
knows no collector and no GlitchTip, and holds no credentials for them.

### Contract

- `User` gains `diagnostics`: `{ available: boolean, optIn: boolean }`.
  `available` says the server relays diagnostics at all; `optIn` is the person's
  choice, stored with the user (`users.diagnostics_opt_in`, false by default).
- `PATCH /v1/me` with `{ "diagnosticsOptIn": boolean }` changes it and returns the
  `User`.
- `POST /v1/diagnostics/traces`: an OTLP/HTTP JSON export request
  (`application/json`), at most 256 KiB. `204` when the collector took it.
- `POST /v1/diagnostics/errors`: a Sentry envelope
  (`application/x-sentry-envelope`), at most 256 KiB. `204` when GlitchTip took it.
- Both need a session. `404 not_found` when the server does not relay that kind
  (answered first, without asking the database), `403 forbidden` when the person has
  not opted in, `503 unavailable` when the target did not take it, `413` and `400` for
  a body that is too large or not what the endpoint relays. A request that breaks the
  contract is `400`, whatever its size; `413` is for a body the contract allows that is
  over 256 KiB. An error report with more than 262144 characters is therefore `400`.

- For every operation of the API: the request line and headers may be 256 KiB together,
  twice the longest request the contract allows, so that a parameter that is too long
  is answered by the API as `400` and not by the HTTP library in its own format.

### Server

- `DIAGNOSTICS_TRACES_URL`: the OTLP/HTTP traces endpoint the app's spans go to, for
  example `http://collector:4318/v1/traces`. `DIAGNOSTICS_ERRORS_DSN`: the DSN of the
  GlitchTip (or Sentry) project for the app's errors. Each is empty by default, which
  turns that half off; `available` is true when either is set. The DSN is a secret of
  the server only in the sense that it is no longer shipped to clients.
- The relay checks before it forwards:
  - traces: a JSON object with `resourceSpans`; every resource names its service once, as
    `garrison-web`, `garrison-android`, `garrison-ios`, `garrison-macos`, `garrison-linux` or
    `garrison-windows`, so an app cannot write spans in the API's name;
  - errors: the first line is a JSON object (the envelope header). The relay replaces
    its `dsn` with the server's and authenticates to GlitchTip with the server's key.
- It forwards with its own HTTP client (5 s, no redirects, no proxy from the
  environment), and adds nothing about the person: no user ID, no address.
- The rate limit of the API applies. A refused or failed relay is logged without the
  body.
- The fuzzer runs against an API without relay targets: with targets, every generated
  report would land in the local collector and GlitchTip, and one they refuse would
  count as a server error.

### App

- `Diagnostics` is the gate: open when somebody is signed in, the server relays, and
  that person opted in. The span exporter and the crash reporter exist from start-up
  and drop everything while the gate is closed; closing it empties what was waiting.
- Spans go to `/v1/diagnostics/traces` and error envelopes to `/v1/diagnostics/errors`
  through `ApiClient`, so they carry the session like any request. These two requests
  create no spans themselves, are sent once, and never show the slow-connection notice.
- When the traces relay answers 403 or 404 the exporter stops asking until the gate
  changes: a server that relays errors only would otherwise refuse a request for every
  API call.
- The Sentry SDK builds the envelope (`SentryCrashReports`, with a transport that
  hands it to the relay); it opens no connection of its own. Its integrations that
  capture errors by themselves are removed, so `ErrorReporter` is the only path, and
  `SENTRY_*` variables of the process change nothing. A report carries the exception,
  its stack, where it was caught, the release, the environment, the name and version
  of the operating system and the SDK's own name and version. The SDK's device, app,
  locale, time zone, screen and page-address details are removed before it is built;
  a test lists every field of the envelope.
- Every uncaught error is still written to the device's log, in every build.
- The `traceparent` header stays on every API request: it goes to the person's own
  server and lets a support request name a trace.
- An error before sign-in, or by somebody who has not opted in, is not reported.
- The settings buttons gain "Diagnostics", only when signed in and `available`. It
  opens a dialog with the "Send diagnostics" switch and one sentence on what is sent.
  The switch is off by default; a change that the server refuses is shown and undone.
- `OTLP_TRACES_URL` and `SENTRY_DSN` are no longer build settings of the app.

### Local stack and tests

- `make up` runs the collector and GlitchTip as before; the API of `make dev-backend`
  and of the e2e stack relays to them.
- Go: unit tests of the checks, integration tests of both relays against a stand-in
  target (taken, refused, slow, redirecting), of the opt-in, and of the static files.
- App: unit tests of the gate, the exporter and the transport; widget tests of the
  server screen and the settings switch.
- End to end, on every platform the suite runs on: nothing reaches GlitchTip before
  opting in; after opting in, an error reaches GlitchTip through the relay
  (`scripts/e2e-crash-check.sh`). The smoke test of the release web build is served by
  the API: it checks the headers, that the page is cross-origin isolated, and that the
  browser talked to its own origin and the identity provider only.

## 4. No other communication

The app, the API and the tools the repo runs contact nothing on their own: no usage
statistics, no update checks, no vendor crash reports. `AGENTS.md` ("Network") lists
the switches and the traffic that is a tool's job (downloads of pinned versions,
vulnerability databases, the release-age questions to pub.dev and the Go proxy).

## 5. Open points

- An image that contains the web build, for deployments that want one container.
- Errors before sign-in are invisible to the operator. A per-device switch on the
  server screen could cover them; it needs a relay that accepts requests without a
  session, which this plan does not open.
