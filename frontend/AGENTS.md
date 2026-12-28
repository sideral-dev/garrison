# frontend

Flutter app: one codebase for iOS, Android, web, macOS, Windows and Linux. Material 3
(`package:material_ui`), `go_router`, `provider`, `package:http`, ARB translations.
The SDK is pinned in `../tools.mk` and lives in `../.bin/`: use `../.bin/flutter` and
`../.bin/dart` (or the `make` targets), never a Flutter or Dart of the system.

## Layout

| Path | Holds | May import |
|---|---|---|
| `lib/main.dart`, `lib/app.dart`, `lib/config/dependencies.dart`, `lib/routing/` | Composition root: wiring, router, app widget | everything |
| `lib/ui/features/<name>/` | `views/` and `view_models/` of one feature | its own feature, `ui/core`, `data/repositories`, `domain`, `utils`, `l10n` |
| `lib/ui/core/` | Theme, keys, shared widgets, localization helpers | `domain`, `utils`, `l10n` |
| `lib/data/repositories/` | The single source of truth of the server, the session and the settings | `data/services`, `domain`, `utils` |
| `lib/data/services/` | API client, server address and its store, token store, preferences, browser, the diagnostics gate, traces, crash reports | `domain`, `utils` |
| `lib/data/services/api/api_models.g.dart` | Generated from `../api/openapi.yaml`. Never edit | |
| `lib/domain/models/` | Models the UI works with | `utils` |
| `lib/config/app_config.dart` | Build-time settings. The only reader of the build environment | |
| `lib/l10n/` | `app_en.arb` (source), `app_pt.arb`; the rest is generated | |
| `lib/utils/` | `Result`, `Command` | |
| `test/` | Unit and widget tests, mirroring `lib/` | |
| `testing/` | Fakes shared by tests: `FakeApi`, stores in memory, `pumpApp` (starts with a server chosen; `builtForServer: false` starts without) | |
| `integration_test/`, `test_driver/` | End-to-end tests against the e2e API stack; `support/stand_in_browser.dart` plays the browser and the person in single sign-on | |
| `tool/` | Code generators and checks the Makefile runs | |
| `web_fonts.lock` | SHA-256 of every fallback font the web build serves. Written by `make fonts-lock` | |
| `android/gradle/verification-metadata.xml` | SHA-256 of every artifact the Android builds download through Gradle. Written by `make gradle-lock`. Never edit | |
| `android/`, `ios/`, `macos/`, `linux/`, `windows/`, `web/` | Platform projects, committed | |
| `.agents/skills/` | Official Flutter, Dart, and package skills (`make skills`, never edited), plus `effective-dart` | |
| `.config/dart_skills/skills_config.json` | Generated skill-installer configuration (kept in sync by `make skills`) | |

`test/architecture_test.dart` enforces the import rules, and that a feature never imports
another feature. The UI may also import `data/services/api/api_error.dart`.
Reference code: `lib/ui/features/auth/` (view model with commands, screen, form) and
`lib/data/repositories/session_repository.dart`. The server screen is
`lib/ui/features/server/`.

## Commands

| Command | Does |
|---|---|
| `make check-fast` | Generated code, pins, format, analysis, translations, dead code, tests with the coverage floor (half a minute). The pre-commit hook runs it |
| `make check` | Adds known vulnerabilities, the age of every locked package, the release web build (WebAssembly and JavaScript, with a `.gz` next to each file worth it), its size budgets and its CSP |
| `make fmt` | Formats the code |
| `make generate` | Regenerates the API models, the pseudo-language and the localizations |
| `make add PACKAGE=<name>` | Adds a package pinned exactly and installs its skills (`DEV=1` for a dev dependency) |
| `make skills` | Installs or updates the official skills and the skills of dependencies |
| `make dev-web` | Runs the app in Chrome with hot reload, on the port the local API allows |
| `make dev-android` / `make dev-desktop` | Runs the app on Android / as a desktop app on this machine |
| `make build-android` | Builds a debug APK, to prove the project builds as it is developed, then the release APKs, one per ABI, each within `APK_BUDGET_KB` |
| `make build-linux` | Builds the release Linux bundle, within `LINUX_BUNDLE_BUDGET_KB` (on Linux) |
| `make perf-device` / `make perf-desktop` | Start-up time and frame times in profile mode on a running Android emulator or device / as a Linux desktop app, against their budgets (about 4 minutes; needs nothing else running) |
| `make gradle-lock` | Rewrites that file from a debug, a profile and a release build with an empty Gradle home, plus the Linux and Windows `aapt2` (several minutes, downloads about 1 GB) |
| `make deps-age` | Fails on a locked package younger than 7 days, unless the Dart, Flutter or Google teams published it; and when Renovate's list of those is out of date (asks pub.dev). Part of `make check` |
| `make fonts` / `make fonts-lock` | Downloads the web fallback fonts, each checked against `web_fonts.lock` / rewrites that file from the pinned SDK's list |

End-to-end tests run from the repo root (`make e2e`): they need the e2e API stack. With
the stack up, `make e2e` (Chrome, compiled to JavaScript and then to WebAssembly),
`make web-smoke` (the release build, served by the e2e API), `make e2e-device` (Android)
and `make e2e-desktop` (Linux) each run one part. A failed root `make e2e` leaves the
API's log in `e2e-api.log`.
`APP_VERSION`, `API_URL`, and `AUTH_CALLBACK_SCHEME` are compiled in (`--dart-define`,
read only in `lib/config/app_config.dart`). `API_URL` is optional and the release web
build gets none: see "Server" below. `APP_ID` (default `dev.sideral.garrison`) sets the
native application/bundle identifier across Android (`GARRISON_APP_ID`), Apple
(`AppId.local.xcconfig`), and Linux (`GARRISON_APP_ID`); `AUTH_CALLBACK_SCHEME` defaults
to `$(APP_ID)` and can be overridden independently (for example, a custom-signed iOS build
connecting to an unmodified server using `dev.sideral.garrison`). Use `frontend/Makefile`
when overriding `APP_ID` so native manifests and Dart's `--dart-define` stay in sync. The
development targets (`make dev-*`) set `API_URL` to the API of `make up`. The app has no
other build setting: it knows no collector and no crash reporting server (see "Diagnostics").
Building the Linux app needs a C++ toolchain and the development files of GTK,
libsecret, WebKitGTK and libsoup (Debian and Ubuntu: `clang cmake ninja-build pkg-config
libgtk-3-dev libsecret-1-dev libwebkit2gtk-4.1-dev libsoup-3.0-dev`); running it needs
their libraries (`libgtk-3-0 libsecret-1-0 libwebkit2gtk-4.1-0 libsoup-3.0-0`). WebKitGTK
and libsoup are there for a web view plugin that `flutter_web_auth_2` links and the app
never uses (see "Single sign-on"); the program is linked against that plugin, so it does
not start without them.
An Android emulator reaches the host's API at `http://10.0.2.2:8080`. Android builds need
JDK 17 (`JAVA_HOME`) and the Android SDK (`ANDROID_HOME`); `make doctor` finds them.

## Rules

- Before writing Dart, read the skill for the task in `.agents/skills/` (architecture,
  routing, localization, HTTP, widget tests, integration tests, primary constructors,
  `dart-write-documentation`). Where a skill and this file differ, this file wins.
- Before writing, reviewing or refactoring Dart, load `effective-dart` in `.agents/skills/`
  and read its relevant `references/` (`style.md`, `documentation.md`, `usage.md`,
  `design.md`) on demand. Where it differs, this file and `analysis_options.yaml` win
  (notably: no `!`, no uninitialized `late`, no `dynamic`, no `as` on external data,
  and `Result<T>` for expected failures).
- Dart is modern Dart: primary constructors (`final class const User({required final
  String id})`), `new` and `factory` in-body constructors, patterns and `switch`
  expressions, null-aware elements (`'key': ?value`). Name boolean properties and flags
  with positive verb phrases (`isRunning`, `canChoose`, `hasPassword`, `offersDiagnostics`).
  Follow the existing files.
- Layers: a view shows state and forwards events. A view model (`ChangeNotifier`) holds
  the state of one screen and exposes a `Command` per action. A repository returns
  `Result` (see Errors). A service wraps one external thing. A view never calls a
  repository's network methods directly, and never a service.
- A view gets its view model through its constructor. The router creates it inside
  `ViewModelHost`, which disposes it. Owned notifiers and services in
  `config/dependencies.dart` use `create:` (with `lazy: false` when eager) so
  `MultiProvider` disposes them (`test/architecture_test.dart`). Attach `dispose:` to the
  provider that owns the resource (for example `Provider<http.Client>` first in
  `MultiProvider` so it closes last), never to an unrelated provider.
- Every `ChangeNotifier` with `async` methods guards `notifyListeners()` with `_disposed`
  (`test/architecture_test.dart`). Every repository method that crosses an `await`
  snapshots the current server and epoch (and user ID for user-scoped writes) before the
  `await` and drops stale results if they changed before mutating state or writing tokens.
- Parameterized sealed state classes and value models in `lib/domain/models/` are
  marked `@immutable` and override `operator ==` and `hashCode` so `context.select`
  avoids spurious rebuilds (`test/architecture_test.dart`,
  `avoid_equals_and_hash_code_on_mutable_classes`).
- Modal dialogs tied to signed-in state (such as diagnostics or account settings) listen
  to session state and dismiss themselves if the session ends.
- Never call `.queryParameters` on an untrusted URI; use `safeParseQuery` /
  `safeQueryParameters` in `lib/utils/safe_uri.dart` (`test/architecture_test.dart`),
  and sanitize `platformDispatcher.defaultRouteName` before `GoRouter` constructs
  `GoRouteInformationProvider`. Validate `Host` headers on loopback listeners; never
  buffer untrusted HTTP response streams without an explicit byte cap.
- Share server-URL policy checks between build-time config (`lib/config/app_config.dart`)
  and runtime services (`lib/data/services/server_url.dart`) through
  `lib/utils/server_url_policy.dart`.
- Call the API only through `ApiClient.send` with an `ApiOperation` and a generated
  `fromJson`, inside a repository. Failures arrive as `ApiError`. The types come from
  the spec: change `api/openapi.yaml`, then `make generate`. The client times every
  request (the slow-connection notice needs nothing from a feature), retries a `GET`
  twice on a network error or 5xx, and never retries anything else, nor a request that
  ran out of time. It follows no redirect (`followRedirects = false`): an API never
  redirects, and the session must not travel on. A redirect is a failure: its 3xx
  status outside the web, a failed request in a browser, where `fetch` refuses it.
- User-visible text comes from `context.l10n` (ARB files), never a literal. A new key
  goes into every language; `make check-fast` fails on a missing, unknown or unused key,
  and a widget test fails on any text that is not translated. API errors are shown with
  `l10n.errorMessage(error)`: through their `code`, never `detail`.
- Colours, radii and text styles come from `Theme.of(context)`. Colour values exist only
  in `lib/ui/core/themes/`.
- Every interactive widget, and every text a test reads, has a key declared in
  `lib/ui/core/keys.dart`. Tests find widgets by key, never by type or English text.
- Every screen is an `AppScreen` or sits in the `AppShell`. Layout follows the window
  width (`LayoutBuilder`), never the platform.
- A new screen is added to `_screens` in `test/ui/accessibility_test.dart`: it must meet
  the tap target, label and contrast guidelines in both themes and both sizes.
- Platform differences live in `lib/data/services/platform/`, behind an interface, with
  a conditional import for the web. Browser-only libraries stay in `*_web.dart` files.
- Each third-party package is imported in one place (`_confined` in
  `test/architecture_test.dart`). Prefer packages published by `flutter.dev` or
  `dart.dev`; a package from anyone else needs operator approval.
- Versions are exact in `pubspec.yaml`, and `pubspec.lock` is committed. Every non-SDK
  package in `dependencies:` must be imported in `lib/` (`test/architecture_test.dart`);
  remove unused packages immediately. Add packages
  with `make add PACKAGE=<name>` (`<name>:<version>` when the newest is too young). A
  locked version must be at least 7 days old, transitive ones too: `make check` fails
  otherwise. Packages whose pub.dev publisher is `dart.dev`, `tools.dart.dev`,
  `flutter.dev` or `google.dev` do not wait (`teamPublishers` in `tool/deps_age.dart`).
  When `deps-age` says Renovate's list is out of date, copy the list it prints into the
  `dart` rule of `renovate.json`. Before adding a package, read what it brings: native
  code, scripts loaded at run time, downloads at build time.
- The session token is read and written only by `TokenStore`. It never goes into
  preferences, logs, spans or error reports. On the web there is no token at all.
- Spans and error reports carry route patterns and error codes, never user input,
  tokens or personal data. They leave the app only as "Diagnostics" says.
- No secrets in `--dart-define` values: they ship to every client.
- `// ignore:` needs the rule name and a reason on the same line.
- Tests use the fakes in `testing/`; nothing is mocked with a library. A test that needs
  time to pass uses `tester.pump(duration)`. `make test` sets `SENTRY_DSN`,
  `SENTRY_RELEASE`, `SENTRY_ENVIRONMENT` and `SENTRY_DIST` in the environment, which the
  Sentry SDK reads: the test that proves they change nothing is skipped without them.
- The Gradle distribution is pinned by `distributionSha256Sum` in
  `android/gradle/wrapper/gradle-wrapper.properties` (the value Gradle publishes at
  `<distributionUrl>.sha256`), and every artifact Gradle downloads by SHA-256 in
  `android/gradle/verification-metadata.xml`. A build fails on an artifact that is
  missing there or does not match. After an update of Flutter, Gradle, the Android
  Gradle plugin, Kotlin or a package with Android code: `make gradle-lock`, review the
  change, `make build-android`. Editing the file by hand, adding `trusted-artifacts`,
  or building with dependency verification lenient or off needs operator approval.
  Renovate updates neither pin.
- Raising a size or performance budget (`WASM_BUDGET_KB`, `BUNDLE_BUDGET_KB`,
  `APK_BUDGET_KB`, `LINUX_BUNDLE_BUDGET_KB`, `START_BUDGET_MS_*`, `FRAME_*_BUDGET_MS_*`,
  `startBudget` in `tool/web_smoke.dart`), lowering `COVERAGE_MIN` in the Makefile, and
  weakening `analysis_options.yaml`, need operator approval.

## Server

- No address of a server is compiled into a release build. The web app talks to the
  origin it was loaded from. Everywhere else the person names the server on the server
  screen (`/server`), where the router sends everybody while none is chosen.
- An address is checked twice before it is chosen: its form (`parseServerUrl`: `https`,
  no user, query or fragment; `http` for this machine only, and never in a release),
  then the server (`GET /v1/auth/methods` must answer as the contract says).
- `ServerRepository` holds the state (loading, none, chosen) and is the only reader and
  writer of `ServerStore`, a preference; `test/architecture_test.dart` enforces that.
  Nothing else keeps an address: `ApiClient` and the single sign-on services ask the
  repository at every call. With no server a call is a `Failure`.
- A server can move or go away. Wherever the app says that the server does not answer
  (the failure screen at start-up, the sign-in methods that cannot be loaded), it
  offers "Change server" next to "Try again", except on the web.
- A token belongs to the server that issued it. `TokenStore` stores the token together
  with its canonical server URL and refuses/clears mismatches on read. Choosing or
  forgetting a server deletes the token before anybody hears of the change, and
  `SessionRepository` starts over: sign-in methods, errors, pending single sign-on
  attempts and answers still on their way are dropped. A call to a server that is not
  the chosen one (`send(..., server:)`, the check) carries no token.
- `--dart-define=API_URL` is optional. Outside the web it is the server a build starts
  with, until the person chooses another. On the web only a build that is not a release
  reads it (development, the end-to-end tests); a release web build that is given one
  does not start (`AppConfig`).
- Tests: `pumpApp` and `startApp` start a build made for one server. Start without
  (`builtForServer: false`, `withConfig: const AppConfig()`) to test the server screen.

## Single sign-on

On the web the page goes to the server and comes back with a cookie. Everywhere else
the provider's page opens in a browser, and the server hands the browser a one-time
code for the app: PKCE binds it to the attempt (`Pkce`), and how it reaches the app
depends on the platform. `SingleSignOn` hides which.

- Android, iOS, macOS: `BrowserSessionSingleSignOn`, the only file that imports
  `flutter_web_auth_2` (`_confined` in `test/architecture_test.dart`). Android gets an
  Auth Tab, which returns the answer to the app that opened it; a browser without them
  gets a Custom Tab, whose answer arrives by the scheme below. iOS and macOS get
  `ASWebAuthenticationSession`.
- Linux, Windows: `LoopbackSingleSignOn`, the system browser and a listener of the app
  on `127.0.0.1` (`platform/loopback_listener*.dart`, RFC 8252 section 7.3). The port is
  free and new for each attempt, and the server is told it (`loopbackPort`). The
  listener answers one `GET /auth/callback` with a page that says the window can be
  closed (translated, no script, nothing from outside), 404 for anything else, and
  closes on that answer, on a newer attempt and on dispose.
- The scheme defaults to the app's ID, `dev.sideral.garrison` (RFC 8252 section 7.1),
  and is configurable via `AUTH_CALLBACK_SCHEME` (which defaults to `APP_ID`): the server
  ends at `<scheme>:/auth/callback`. Android keeps a static `namespace` (`garrison.app`)
  decoupled from `applicationId` and declares the package's `CallbackActivity` for
  `${authCallbackScheme}` and nothing else; the Apple property lists claim no link.
  `garrison://` is gone: nothing may register or accept it again.
- An answer is taken once, for the newest attempt, and only while the server that
  attempt started at is still the chosen one. Native and desktop flows bind the callback
  with RFC 8252 PKCE S256 (plus the one-shot loopback listener and `Host` allowlist on
  desktop) rather than a separate client-side `state` parameter; the server-to-IdP hop
  uses server-side `state` and `__Host-garrison-oidc`. `SingleSignOnRefused` carries a
  typed `ErrorCode` parsed at `readCallback`. A person who closes the browser ends the
  attempt and sees no error. Every other end without a code is "did not complete".
- The provider's page is never shown by a view inside the app, which could read what
  is typed. The package's own desktop side would do that (`useWebview`, a WebKitGTK or
  WebView2 window): it is not used, `useWebview` is passed as false, and nothing but the
  one file may import the package, `desktop_webview_window` or `window_to_front`.
- Flutter's own deep-link routing stays off on Android and iOS.
- End to end, nobody is there to sign in: `make e2e-desktop` registers a stand-in as
  the default browser of the run (`tool/e2e_desktop.sh`), and `make e2e-device` plays
  the device's browser from the host (`tool/e2e_device_browser.sh`), handing the
  server's final link to the device as a browser would. Not covered on Android: the
  provider's page inside the device's browser, and an Auth Tab's direct return.

## Diagnostics

"Diagnostics" are the app's traces and the reports of its uncaught errors. Both are off
until the signed-in person turns them on, and both go through the API.

- `Diagnostics` is the gate: open only while somebody is signed in, the server relays
  (`User.diagnostics.isAvailable`) and that person agreed (`isOptedIn`). It follows the
  session, so signing out, a session the server ends, another server and a withdrawn
  agreement close it. Whatever keeps or sends a diagnostic asks it first and listens to
  it: when it closes, what was waiting is thrown away.
- Spans go to `POST /v1/diagnostics/traces` as the generated `TraceExport`
  (`RelaySpanExporter`), under the service name `garrison-<platform>` (`web`, `android`,
  `ios`, `macos`, `linux`, `windows`): the server refuses another. Reports go to
  `POST /v1/diagnostics/errors` as a Sentry envelope (`SentryCrashReports`). Both use
  `ApiClient.relay`: the request carries the session and a `traceparent`, leaves no
  span, does not count as slow, and is sent once. Never send a diagnostic with
  `ApiClient.send`: sending spans would then make spans for ever.
- The Sentry SDK writes the envelope and sends nothing: it gets a transport that hands
  the bytes to `ApiClient`, a DSN that names no server, no integration that catches
  errors by itself, and nothing from `SENTRY_*` variables. `SentryCrashReports` is the
  only file that imports `package:sentry`.
- A report carries the exception, its stack, where it was caught, the release, the
  environment and the operating system's name and version. A test lists every field of
  the envelope: a new one fails it. Never put user input in an exception's text.
- The `traceparent` header stays on every API request, whatever the person chose: it
  goes to their own server and lets a support request name a trace.
- The choice is the "Send diagnostics" switch (`SettingsActions`), shown only to a
  signed-in person whose server relays. It is kept by the server
  (`SessionRepository.setDiagnosticsOptIn`), not on the device.
- No origin, DSN or endpoint of a collector or an error tracker belongs in the app, its
  build settings or its Content-Security-Policy.

## Errors

Every error is caught: as a value where it is expected, by a net where it is not. None
is dropped, and none leaves a screen waiting for ever. `make check-fast` enforces what a
tool can check; the rest is on you.

- An expected failure is a value. A repository or service method that can fail returns
  `Result<T>` and is marked `@useResult`: the analyzer rejects a call that ignores the
  result, and an architecture test rejects the method without the mark. Handle a
  `Result` with a `switch`; the compiler rejects one that misses a case. The same holds
  for every sealed type (`SessionState`, `SingleSignOnResult`) and enum: no `default`
  and no `_` case over them, so a new case does not compile until it is handled.
- A service catches what the one thing it wraps can throw, at the call, by type, and
  turns it into a `Failure` or a documented fallback. Read the package's source to know
  what it throws; the HTTP client, the keystore and the preferences each fail in ways
  their documentation does not list. Never `catch (e)` without `on`. `on Object` is
  allowed only in `SharedPreferencesStore` (platform storage errors are not Dart
  `Exception`s) and `ErrorReporter` (preventing infinite recursion if crash reporting
  itself throws an `Error`).
- The HTTP client given to `ApiClient` reports every transport failure as a
  `ClientException` (`createApiHttpClient`), and on native platforms enforces TLS 1.3 so
  BoringSSL negotiates `X25519MLKEM768` without downgrading to TLS 1.2 (direct
  `HttpClient`/`IOClient`/`SecurityContext` construction is confined to
  `http_client_io.dart` by `test/architecture_test.dart`). `ApiClient.send` turns it into
  an `ApiError`. A request has a deadline.
- An empty `catch` block has a comment that says why nothing is done.
- Never `throw` inside `catch`: `rethrow`, or `Error.throwWithStackTrace`, keeps the
  stack.
- Futures: `await` it, or wrap it in `unawaited(...)` to say that nobody waits. That
  includes a callback: `onPressed: () => unawaited(command.execute())`, never the bare
  method. Never `.ignore()`.
- Streams: every `.listen(` call in `lib/` gets an `onError:` handler
  (`test/architecture_test.dart`).
- Nulls: handle them. No `!`, no `late` field without a value, no `dynamic`, no `as` on
  data from outside (JSON, plugins): match its type with a pattern instead (checked
  against `jsonDecode(...) as` in `lib/` and `tool/` by `test/architecture_test.dart`).
- A bug still ends somewhere. `Command` turns an exception from its action into a
  `Failure` the screen shows, and reports it: run user actions through a command.
  Anything that puts the app in a loading state leaves it in `finally` or in a `catch`
  that rethrows (`SessionRepository.restore`, `SettingsRepository.load`).
- Uncaught errors end in `ErrorReporter`, through `FlutterError.onError`,
  `PlatformDispatcher.onError` and the guarded zone in `main.dart` (the web has no
  `PlatformDispatcher.onError`). Code that catches a bug and carries on hands it over
  with `FlutterError.reportError`. Do not add another handler.
- `ErrorReporter` writes each error to the device's log, in every build and whatever
  the person chose. It also hands the error to `SentryCrashReports`, which sends it only
  through the diagnostics gate (see "Diagnostics"): an error before sign-in, or of
  somebody who has not agreed, stays on the device. An expected failure (`ApiError`) is
  shown, not reported. Locally the reports the server relays are at
  http://localhost:8010.
- Every failure a user can meet has a test that produces it: the server down, a 4xx, a
  5xx, a body that breaks the contract, a deadline, a store that fails.

## Performance

Each platform has a size budget, a start-up budget and, outside the web, frame-time
budgets. All are variables at the top of the Makefile.

| Measure | Web | Android | Linux desktop |
|---|---|---|---|
| Size | `WASM_BUDGET_KB`, `BUNDLE_BUDGET_KB` (`make bundle-budget`) | `APK_BUDGET_KB`, each release APK (`make build-android`) | `LINUX_BUNDLE_BUDGET_KB` (`make build-linux`) |
| Start-up | `startBudget` in `tool/web_smoke.dart` (`make web-smoke`) | `START_BUDGET_MS_ANDROID` (`make perf-device`) | `START_BUDGET_MS_LINUX` (`make perf-desktop`) |
| Frame times | none: see below | `FRAME_BUILD_*` and `FRAME_RASTER_*_BUDGET_MS_ANDROID` (`make perf-device`) | the same with `_LINUX` (`make perf-desktop`) |

- Android is measured by the release APK of one ABI (`--split-per-abi`): the file one
  device installs. The APK for all ABIs is three times that and nobody's download.
- `make perf-device` and `make perf-desktop` run `tool/perf.sh`: `START_RUNS` times
  `flutter run --profile --trace-startup` (the median of the time to the first frame on
  screen is judged), then `flutter drive --profile` of `integration_test/perf_test.dart`,
  which drives the main flows inside `watchPerformance`, three passes. `tool/perf_check.dart`
  prints the numbers and compares them with the budgets. Results: `build/perf/<platform>/`.
- The run needs the device and nothing else. The test scripts its own server (`FakeApi`)
  and keeps nothing on the device, so it measures the app alone. Never point it at a
  real API.
- A new screen or flow joins the journey in `integration_test/perf_test.dart`. No screen
  has a long list yet; the first one that does is scrolled there.
- In profile mode `tester.enterText` reaches a field only after
  `binding.testTextInput.register()`: the framework accepts the test's client ID in
  debug builds only.
- The budgets come from an emulator and from a container that draws without a GPU, on a
  busy laptop, with about three times the measured value as headroom. They catch a
  gross regression anywhere. They say nothing about real speed: a claim about that is
  measured in profile mode on a real device.
- When to run: after a change to start-up (`main.dart`, `buildDependencies`, the
  start-up gate), to navigation, to the theme or a shared widget, to a list, and after
  a Flutter update. The report of the change states the numbers. A regression is
  fixed, or explained to the operator before the change is called done.
- The web has no frame-time run. `flutter drive --profile -d web-server` does report
  frame times, but its raster time is only what the page's own thread spends handing
  the drawing over (the browser's GPU process is not seen), on a clock of 0.1 ms; and
  it would need a build and budgets of its own.

## Hot reload

When the Dart and Flutter MCP server is connected and an app is running, after editing a
`.dart` file under `lib/` (not for comments or whitespace only):

- find the running app with the `dtd` tool (or `list_running_apps`);
- call `hot_reload` after a change to widgets or simple methods;
- call `hot_restart` after a change to state initialization (`initState`), global or
  static state, or `main()`.

Edits outside `lib/` (tests, tools) trigger neither. This is the official Flutter rule
(`flutter/agent-plugins`, `rules/flutter-hot-reload.md`).

## Platforms

- Web: `make build-web` makes one build for any server (no `API_URL`), with `--wasm`,
  `--no-web-resources-cdn`, bundled fonts, `--web-content-hash` and
  `--no-deprecated-js-interop`. It then writes the Content-Security-Policy into
  its `index.html` (`tool/web_csp.dart`: the app's own origin and nothing else;
  allowing another origin needs operator approval) and a `.gz` next to every file
  worth compressing (`tool/web_gzip.dart`). The build holds the app twice: WebAssembly
  (`main.dart.<hash>.wasm`), which Chromium, Safari (26.2+) and Firefox (147+) load
  via `wasmAllowList` in `web/flutter_bootstrap.js`, and JavaScript
  (`main.dart.<hash>.js`), which older browsers and browsers without the required
  WebAssembly features load. Code must work in both:
  integers are 64-bit in one and JavaScript numbers in the other, and browser libraries
  are reached through `package:web` and `dart:js_interop` only.
- The release build is in `build/web-release`, never in `build/web`: the Flutter tools
  compile every WebAssembly or profile run of the web app (`flutter drive`, `flutter
  run`, so `make e2e` too) into `build/web`, and would replace the release build under
  the API that serves it.
- Web, serving: the API serves `build/web-release` (`WEB_DIR`), on the origin of the API.
  `precache_manifest.json` says which files are named by their content (`urlHashed`):
  those are cached for good, every other file (`index.html`, `flutter_bootstrap.js`,
  `canvaskit/**`, `fallback-fonts/**`) is revalidated. `make web-smoke` checks the
  headers, the caching, the `.gz` copies, that the page is cross-origin isolated, and
  that the browser talked to the app's origin and the identity provider only
  (`tool/web_smoke.dart`; its checks have tests in `test/tool/web_smoke_test.dart`).
- Web fonts: the app bundles Roboto. For other scripts and emoji the engine fetches a
  font when text first needs it, from `fallback-fonts/` on the app's own origin
  (`web/flutter_bootstrap.js`). `make fonts` fills `web/fallback-fonts/` (git-ignored)
  from Google's font server, each file checked against `web_fonts.lock`. After a Flutter
  update, `make fonts-lock` and review the change. Do not bundle more fonts as assets:
  an asset is loaded by everybody at start-up.
- Android: `allowBackup` is off, `usesCleartextTraffic="false"` is explicit in the main
  manifest (overridden with `tools:replace` in debug only), and every `<exclude>` in
  `data_extraction_rules.xml` sets `path="."` (`test/tool/checks_test.dart`). Do not
  change any of them.
- Android: `namespace` is static (`garrison.app`) while `applicationId` and the OIDC
  callback scheme placeholder (`${authCallbackScheme}`) come from build configuration. The
  manifest exports two activities, the launcher and the callback of single sign-on. A test
  reads the manifest, Gradle build file, and Apple xcconfig/property lists
  (`test/tool/checks_test.dart`): a new link filter or URL type fails it.
- iOS, macOS: single sign-on needs nothing in `Info.plist`. Neither is built anywhere
  yet, so their side of it has not run.
- macOS: the App Sandbox stays on, with outgoing network access only.
