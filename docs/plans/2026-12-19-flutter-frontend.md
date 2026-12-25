# Plan: Flutter frontend

The app in `frontend/` is one Flutter codebase for iOS, Android, web, macOS, Windows and
Linux. The API, its contract and the local services are as `2026-12-14-bootstrap.md`
describes them, and this plan follows that plan's security, performance and automation
rules. Which server the app talks to, and the consent for its traces and error reports,
are in `2026-12-21-server-choice-and-diagnostics.md`; what an error report holds is in
`2026-12-21-crash-reporting.md`; the speed checks are in
`2026-12-21-performance-baseline.md`.

## 1. Decisions

| Topic | Decision |
|---|---|
| SDK | Flutter stable, pinned in `tools.mk` by version and commit, installed into `.bin/flutter-sdk` by `make setup`. `.bin/flutter` and `.bin/dart` are the only Flutter and Dart the repo uses, locally and in CI |
| Architecture | Flutter's recommended layers: `data` (services, repositories), `domain` (models), `ui` (views and view models per feature). MVVM with `ChangeNotifier`, commands and a `Result` type |
| UI | Material 3 (`package:material_ui`), one theme built from the design tokens, light and dark |
| Routing | `go_router`, path URLs on web, redirects decided by the session |
| Dependency injection | `provider`, wired in one place (`lib/config/dependencies.dart`) |
| HTTP | `package:http`. The browser client on web (cookies), the `dart:io` client elsewhere |
| API types | Generated from `api/openapi.yaml` by `tool/generate_api.dart` into `lib/data/services/api/api_models.g.dart`. The generator stops on a schema it does not understand |
| Translations | `flutter_localizations` and `intl` with ARB files (`gen-l10n`), English and European Portuguese |
| Session | Web: the HttpOnly cookie. Everywhere else: a bearer token in the OS keystore (`flutter_secure_storage`) |
| Single sign-on | Web: the page goes to the provider and comes back. iOS, Android and macOS: a browser session of the system that returns the answer to the app that opened it (`flutter_web_auth_2`). Windows and Linux: the system browser and the app's listener on the loopback interface. Then a PKCE code exchange (`2026-12-22-native-sign-in.md`) |
| Web compiler | WebAssembly (`flutter build web --wasm`) with the JavaScript build as fallback. Flutter's loader picks: Chrome and Edge get WebAssembly, every other browser JavaScript |
| Errors | Expected failures are values (`Result`). Everything else ends in one reporter, fed by three hooks that together see every uncaught error |
| Telemetry | W3C `traceparent` on every request; spans exported over OTLP/HTTP JSON by a small exporter in the repo, on every platform |
| Agent tooling | Official Flutter and Dart skills (`flutter/agent-plugins`), the Dart and Flutter MCP server, the hot-reload rule, package skills, `skills_lint` |

Third-party packages are limited to what Flutter and Dart do not ship themselves:
`provider`, `flutter_secure_storage`, `flutter_web_auth_2`, `sentry`, and
`dart_code_linter` (development only). Everything else is published by `flutter.dev`, `dart.dev`, `tools.dart.dev`,
`labs.dart.dev` or `google.dev`.

## 2. Layout

```
frontend/
  lib/
    main.dart                  entry point: the error guard, dependencies, runApp
    app.dart                   MaterialApp.router, theme, locale
    config/                    build-time settings, dependency wiring
    data/services/             API client, token store, preferences, browser, telemetry
    data/services/api/         generated models, ApiError, request timing
    data/repositories/         session, settings: the single source of truth of each
    domain/models/             models the UI works with
    routing/                   routes and the router
    ui/core/                   theme, shared widgets, localization helpers
    ui/features/<name>/        views/ and view_models/ of one feature
    l10n/                      ARB files and the generated localizations
    utils/                     Result, Command
  test/                        unit and widget tests, mirroring lib/
  testing/                     fakes shared by tests
  integration_test/            end-to-end tests against the e2e API stack
  test_driver/                 driver for `flutter drive`
  tool/                        code generator and checks, run by the Makefile
  android/ ios/ macos/ linux/ windows/ web/   platform projects, committed
```

Import rules, enforced by `test/architecture_test.dart`:

| Layer | May import |
|---|---|
| `ui/features/<name>` | `ui/core`, `domain`, `data/repositories`, `routing`, `utils`, `l10n` |
| `ui/core` | `domain`, `utils`, `l10n` |
| `data/repositories` | `data/services`, `domain`, `utils` |
| `data/services` | `domain`, `utils`, `config` |
| `domain`, `utils` | nothing above them |

A feature never imports another feature. A view never imports a service.

## 3. API client and auth

- `ApiClient` is the only code that sends HTTP requests. It adds the `traceparent`
  header, the bearer token in token mode, times each request for the slow-connection
  notice, and turns every failure into an `ApiError` with the contract's `ErrorCode`,
  the trace ID, field errors and `Retry-After`. A network failure is `unavailable` with
  status 0. An unknown code from a newer server is `internal`.
- Generated models have `fromJson` and `toJson` and reject JSON that does not fit.
  Enums that the contract says may grow (`ErrorCode`) fall back to their declared
  default.
- `SessionRepository` holds the signed-in user and notifies the router. It signs in with
  a password, through single sign-on, and signs out; a 401 from any request clears the
  local session.
- Retries: only requests that are safe to repeat (`GET`), twice, and only for network
  errors and 5xx. A request that runs out of time (30 seconds) is ended and not tried
  again.
- On iOS, Android and desktop the HTTP client is wrapped so that every transport
  failure, a failed TLS handshake included, is a network error like any other.
- A release build refuses an API or telemetry URL that is not `https`, unless it points
  at this machine.
- The token is stored with `flutter_secure_storage`: Keychain (this device only, when
  unlocked), Android Keystore, libsecret, Windows Credential Manager. It never goes to
  preferences, logs or spans. A keystore that stops answering in the middle of a run
  does not sign the person out: the token already read stays in use for that run.
- Single sign-on outside the web: a random 32-byte verifier, its SHA-256 as
  `codeChallenge`, and the system's browser, never a web view inside the app. How the
  code comes back is in `2026-12-22-native-sign-in.md`: a browser session that answers
  only the app that opened it on Android, iOS and macOS, a listener on the loopback
  interface on Linux and Windows. An answer is accepted once, for the newest attempt and
  for the server it was started with. The button stays usable, so a person who closed
  the browser taps it again.

## 4. UI

- Screens: the server's address (not on the web), sign-in (password form, single sign-on button, both or neither as the server
  says), home, not found, failure with retry and trace ID. A shell around signed-in
  screens: a navigation rail that collapses on wide windows, a drawer on narrow ones.
- Every screen is a `Scaffold` inside `SafeArea`. Layout follows the window width
  (`LayoutBuilder`), not the platform.
- Every interactive widget and every text a test reads has a `Key` from
  `lib/ui/core/keys.dart`. Tests find widgets by key, never by English text.
- Colours, radii and text styles come from the theme. No colour literal outside
  `lib/ui/core/themes/`.
- A request in flight for over 3 seconds shows the slow-connection notice: a polite live
  region that blocks nothing.
- The theme and the language are remembered on the device (`shared_preferences`).

## 5. Translations

- `lib/l10n/app_en.arb` is the source; `app_pt.arb` holds European Portuguese and the
  app runs it as `pt_PT`, so dates and the framework's own texts are European too. Any
  Portuguese device gets it.
- User-visible text comes from `AppLocalizations`, never a literal. API errors are shown
  through their `code`, never `detail`; the mapping is an exhaustive `switch`, so a new
  code in the contract does not compile until it is translated.
- `en_XA`, a pseudo-language generated from the English file (accented and 30% longer),
  is offered in debug builds only. A widget test renders every screen in it and fails on
  any text that is not bracketed, which is how a hard-coded string is caught.
- `make check-fast` fails on a key missing in a language, a key no code uses, and a
  stale generated file.

## 6. Telemetry and errors

- `Tracer` creates a span per API request (named by method and route pattern) and per
  route change. Every request carries `traceparent`. The spans themselves are batched
  and posted, as OTLP/HTTP JSON, to the API's relay, and only while the signed-in
  person has agreed to send diagnostics.
- Spans carry the route pattern, the method and the status. Never a URL with its query,
  user input, a token or personal data.
- An expected failure is a value, never an exception: services and repositories return
  `Result`, and a function that returns one is marked `@useResult`, so the analyzer
  refuses a call that drops it. Each service catches what the one thing it wraps can
  throw, by type, at the call.
- What is left is a bug, and three nets catch it. A `Command` turns an exception from
  its action into a failure the screen shows, and reports it. Loading at start-up
  (`restore`, `load`) always leaves its loading state. A widget that fails to build is
  replaced by a placeholder in release builds.
- `ErrorReporter` is where every uncaught error ends: `FlutterError.onError` (the
  framework, and code that calls `FlutterError.reportError`), `PlatformDispatcher.onError`
  (asynchronous errors on iOS, Android and desktop) and a guarded zone around the whole
  app (the same on the web, where the engine has no `PlatformDispatcher.onError`). It
  writes to the device's log in every build and sends the error to GlitchTip
  (`2026-12-21-crash-reporting.md`).
- A second analysis pass (`dart_code_linter`) forbids the ways around the compiler:
  `!`, `dynamic`, `late` without a value, an async function passed where nobody awaits
  it, `throw` inside `catch`.

## 7. Platforms

| Platform | Notes |
|---|---|
| Web | Built with `--wasm` and `--no-web-resources-cdn`, with bundled fonts: nothing loads from a third party. `tool/web_csp.dart` writes a Content-Security-Policy into the built `index.html` that allows only the app's own origin, which is also where its API is. No inline script, no `eval`. The build names its entrypoints and assets by their content (`--web-content-hash`), writes a `.gz` next to each file worth compressing, and makes a deprecated browser library a compile error (`--no-deprecated-js-interop`). Roboto is bundled; for other scripts and emoji the engine fetches a font when text first needs it, from `fallback-fonts/` on the app's own origin (`fontFallbackBaseUrl` in `web/flutter_bootstrap.js`), never at start-up. `make fonts` downloads those fonts (the list compiled into the pinned SDK, 727 files, about 35 MB) from Google's font server at build time, each checked against its SHA-256 in `web_fonts.lock`; they are not in git. The app starts when the browser blocks storage; choices are then not remembered. The API serves the build (`WEB_DIR`) with the headers that make the page cross-origin isolated, so the WebAssembly renderer also uses threads |
| Android | `allowBackup` off and data extraction rules that exclude everything, cleartext traffic allowed in debug builds only, the callback activity of the sign-in package declared for the scheme `dev.sideral.garrison` only, Flutter's own deep-link routing off |
| iOS, macOS | No URL scheme registered: the system's sign-in session returns the answer itself. macOS runs in the App Sandbox with outgoing network access only, and keeps the token in the login keychain: the data protection keychain needs a provisioning profile, which comes with signing |
| Windows, Linux | Project files only. Linux needs libsecret, and WebKitGTK and libsoup for a web view plugin the sign-in package links and the app does not use; without a keyring the token stays in memory for the run |

App ID on every platform: `dev.sideral.garrison`.

## 8. Gates

`make -C frontend check-fast` (half a minute, no network): generated code is current
(API models, localizations, pseudo-language), every dependency is pinned exactly, format,
analysis, translations, dead code, unit and widget tests with the coverage floor.

`make -C frontend check` adds: known vulnerabilities in the locked dependencies
(`osv-scanner`), the release web build, its size budgets and its CSP.

| Gate | Tool |
|---|---|
| Format | `dart format` |
| Analysis | `flutter analyze`, infos fatal: `flutter_lints` plus strict casts, inference and raw types, and the extra rules in `analysis_options.yaml`. Then `dart_code_linter` with the rules listed there under its name |
| Dead code | `dart_code_linter`: unused files, declarations and class members |
| Architecture | `test/architecture_test.dart`: import rules between layers and features, one home per third-party package, browser-only libraries in `*_web.dart`, no colour value outside the theme, no key outside `keys.dart`, the build environment read in one file, `@useResult` on every function that returns a `Result` |
| Tests | `flutter test`, random order; line coverage of hand-written code at least `COVERAGE_MIN` (90), and no file of `lib/` that no test loads. The entry point and the browser-only files cannot load in a unit test; the end-to-end runs cover them |
| Accessibility | Widget tests check every screen against Flutter's guidelines (tap target size on Android and iOS, labelled tap targets, text contrast) in both themes and at phone and desktop size |
| Translations | `tool/check_l10n.dart`; a widget test renders every screen in the pseudo-language |
| Dependencies | Exact versions in `pubspec.yaml`, no overrides, `pubspec.lock` committed, `--enforce-lockfile` on install; `tool/check_pins.dart` |
| Vulnerabilities | `osv-scanner` on `pubspec.lock` |
| Release age | `deps-age`, part of `make check`, fails on a locked version younger than 7 days. Renovate holds direct updates back by the same rule; its weekly refresh of the lock file does not, so this gate is what stops a young transitive package. The Flutter SDK does not wait, nor does a package whose pub.dev publisher is `dart.dev`, `tools.dart.dev`, `flutter.dev` or `google.dev`: the gate asks pub.dev who published a young package. Renovate cannot, so `renovate.json` names the direct dependencies from those publishers, and the gate fails when that list is out of date |
| Fonts | `web_fonts.lock` must list exactly the fallback fonts of the pinned SDK (a test), and every downloaded font must match its SHA-256 |
| Web size | `main.dart.wasm` under `WASM_BUDGET_KB` and `main.dart.js` under `BUNDLE_BUDGET_KB`; raising either needs operator approval |
| Skills | `skills_lint` on `.agents/skills` and `frontend/.agents/skills`, as a test |
| Generators | `tool/generate_api.dart` and the check tools have their own tests in `test/tool/` |

End-to-end, on the e2e API stack with real Postgres, Valkey and Authelia (`make e2e`):

- `make -C frontend e2e`: `integration_test` drives the app in Chrome through
  `flutter drive`, with a Chrome for Testing and chromedriver pair pinned by SHA-256 in
  `tools.mk`. It runs twice: compiled to JavaScript, then to WebAssembly, and a test
  fails when a run is not on the compiler it claims. Both are debug builds, because
  Flutter's test tools (text entry, the contrast check) need one. Each test starts on a
  clean device: no session, no preferences. A test fails on a 5xx response, an uncaught
  error or an accessibility guideline violation even when its assertions pass. Closing
  and opening the app is part of the tests: the session and the language must come back
  from where the platform keeps them.
- `make -C frontend web-smoke`: the release web build, served by the API of the e2e
  stack, in the same Chrome. It first checks the server's headers on the page and on a
  file named by its content (framing, isolation, caching, gzip), then runs the page, driven from outside through the accessibility tree. Three
  browsers, each with a clean profile. The first must get the WebAssembly build; it
  signs in through Authelia with single sign-on and fails on a missing or violated CSP,
  a console error, a request to another origin, or a session a script can read. The
  It also types Japanese and Arabic: their fonts must come from the app's origin, and
  no fallback font may be fetched before that text is on screen. The second reports no
  WebAssembly features and must get the JavaScript build. The third blocks storage and
  must still reach the sign-in screen. Each build must show its first
  screen within a time budget.
- `make -C frontend e2e-desktop`: the same `integration_test` file as a Linux desktop
  app, under a virtual display with a keyring, where the session is a token in the
  keystore. CI runs it; on a Linux machine `make e2e E2E_TARGETS="e2e web-smoke
  e2e-desktop"` does.
- `make -C frontend e2e-device`: the same file on an Android emulator or device, where
  the token is in the Android Keystore. It is run by hand: CI has no emulator.

When `make e2e` fails it keeps the API's log in `e2e-api.log`, with the trace ID of every
request.

## 9. Agent tooling

- `frontend/.agents/skills/` holds the official skills from `flutter/agent-plugins`
  (which include the Dart team's) and the skills shipped by dependencies. `make -C
  frontend skills` installs and updates them with `package:skills`;
  `frontend/.config/dart_skills/` records their sources and is committed with them.
- `.mcp.json` starts the Dart and Flutter MCP server from the pinned SDK.
- `frontend/AGENTS.md` carries the official hot-reload rule and the repo's own rules.
- The repo's skills `add-screen`, `add-component`, `add-endpoint` and `debug-failure`
  describe the Flutter workflow.

## 10. CI

The `frontend` job installs the pinned SDK and runs `make -C frontend check`. The
`android` job builds a debug APK (`make -C frontend build-android`), so an update of
Gradle, the Android Gradle plugin or Kotlin is built before it merges. The `e2e` job runs
`make e2e` (the app in Chrome on both compilers, the release web build, the Linux desktop
app), then `make api-fuzz`. Nothing is cached, so every run checks the SDK's commit and
each package's content hash again.

Renovate updates pub packages under the 7-day rule, and the Flutter pin, Chrome for
Testing and the packages of the Dart, Flutter and Google teams without waiting. Chrome's release dates come from Chrome's release list, since Chrome for Testing
publishes none. The Dart SDK constraint follows the Flutter update and never gets a pull
request of its own. A new digest of an unchanged image tag has no release date and is
proposed at once.

## 11. Risks and open points

- macOS and iOS need Xcode and Windows needs a Windows host: those builds are not part
  of `make check` and are not built anywhere yet. Linux desktop is built and tested in
  CI. Android is built in CI and tested by hand (`make dev-android`, `make e2e-device`).
- Single sign-on outside the web is tested end to end on Linux and Android with a
  stand-in for the system's browser, which signs in at Authelia and hands the answer
  back the way the browser would. The provider's page inside a real browser, an Auth
  Tab's direct return on Android, and everything on iOS, macOS and Windows are not run.
- Firefox and Safari get the JavaScript build: Flutter's loader enables WebAssembly for
  Chromium browsers only. `wasmAllowList` in the loader's configuration changes that.
- Building the web app downloads the fallback fonts from `fonts.gstatic.com`. A build
  without network needs `web/fallback-fonts/` filled beforehand.
- The end-to-end tests run a debug build; the release build is covered by `web-smoke`
  only for start-up, single sign-on and the CSP.
- The SDK's engine builds are downloaded by the Flutter tool over HTTPS, named by the
  pinned commit; they have no separate checksum pin.
- A release build for a store should add `--obfuscate --split-debug-info`; that belongs
  to the release pipeline.
- `dart_code_linter`, `provider`, `flutter_secure_storage`, `flutter_web_auth_2` (with
  the web view and window packages it depends on) and `sentry` are not published by the
  Flutter or Dart teams. Each is confined to one file or to the
  build.
- Not set up: store builds, desktop installers and signing, the app's own icons.
