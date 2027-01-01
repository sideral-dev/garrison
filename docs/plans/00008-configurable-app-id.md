# Configurable application ID and native OIDC callback scheme

Garrison ships with `dev.sideral.garrison` as its default reverse-domain application
identifier and native single sign-on callback scheme (RFC 8252 section 7.1). People who
build or fork the Flutter app — including anyone signing an iOS build under their own
Apple Developer team, or deploying a rebranded app alongside their own server — need to
override the application ID and callback scheme at build and deploy time without editing
tracked source files.

## 1. Decisions

| Topic | Decision |
|---|---|
| Default app ID and scheme | `dev.sideral.garrison` remains the default in both the API and the Flutter app |
| Android `namespace` | Static, neutral `garrison.app` (`MainActivity.kt` moves to `kotlin/garrison/app/MainActivity.kt`), decoupled from `applicationId` so changing `APP_ID` never requires moving Kotlin sources |
| Frontend build knobs | `APP_ID` (default `dev.sideral.garrison`) and `AUTH_CALLBACK_SCHEME` (default `$(APP_ID)`). Supporting both covers stock builds, full forks (`APP_ID=com.acme.garrison` with matching backend config), and self-signed builds connecting to an unmodified server (`APP_ID=com.alice.garrison AUTH_CALLBACK_SCHEME=dev.sideral.garrison`) |
| Backend setting | `OIDC_NATIVE_REDIRECT_SCHEME` (default `dev.sideral.garrison`), validated as a lowercase reverse-domain URI scheme |
| Scheme validation | Both API (`config.Config`) and app (`AppConfig`) accept only lowercase reverse-domain URI schemes (`^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+$`, max 253 bytes), rejecting web/dangerous schemes (`http`, `https`, `javascript`, `data`, `file`) and malformed values at startup |
| Platform copyright metadata | Generic `garrison` / `Garrison contributors` in Windows `Runner.rc` and macOS `AppInfo.xcconfig` |

## 2. Backend and API contract

- `api/openapi.yaml`: document `GET /v1/auth/oidc/start` (`sessionMode=token`) as
  redirecting to `<OIDC_NATIVE_REDIRECT_SCHEME>:/auth/callback?code=...` (default
  `dev.sideral.garrison:/auth/callback`) when `loopbackPort` is omitted, then regenerate
  Go and Dart code.
- `backend/internal/platform/config/config.go`:
  - Add `OIDCNativeRedirectScheme string` (`env:"OIDC_NATIVE_REDIRECT_SCHEME"`,
    `envDefault:"dev.sideral.garrison"`).
  - Validate it in `Config.validate` against the lowercase reverse-domain scheme rule
    without echoing the rejected value in error messages.
  - Regenerate `backend/.env.example`.
- `backend/internal/feature/auth/oidc.go`:
  - Add `NativeRedirectScheme string` to `OIDCSettings`.
  - In `OIDC.back`, build `&url.URL{Scheme: scheme, Path: "/auth/callback"}` using
    `cmp.Or(o.settings.NativeRedirectScheme, defaultNativeRedirectScheme)`.
- `backend/internal/app/app.go`: pass `cfg.OIDCNativeRedirectScheme` into `auth.OIDCSettings`.

## 3. Flutter app and platform projects

- `frontend/lib/config/app_config.dart` (the single reader of the build environment):
  - Read `AUTH_CALLBACK_SCHEME` via `String.fromEnvironment`, defaulting to
    `dev.sideral.garrison`.
  - Validate non-empty values against the same lowercase reverse-domain scheme pattern.
- `frontend/lib/data/services/browser_session_sign_on.dart` and
  `frontend/lib/config/dependencies.dart`:
  - Accept `scheme` on `BrowserSessionSingleSignOn` (defaulting to `dev.sideral.garrison`)
    and pass `config.authCallbackScheme` from `buildDependencies`.
- Android (`frontend/android/`):
  - Set `namespace = "garrison.app"` and move `MainActivity.kt` to
    `android/app/src/main/kotlin/garrison/app/MainActivity.kt`.
  - Read `applicationId` from Gradle property `garrison.appId` or env `GARRISON_APP_ID`
    (default `dev.sideral.garrison`), and `authCallbackScheme` from Gradle property
    `garrison.authCallbackScheme` or env `GARRISON_AUTH_CALLBACK_SCHEME` (default `appId`).
  - Expose `manifestPlaceholders["authCallbackScheme"] = authCallbackScheme` and use
    `<data android:scheme="${authCallbackScheme}"/>` in `AndroidManifest.xml`.
  - Update `frontend/tool/e2e_device_browser.sh` to accept `APP_ID` and
    `AUTH_CALLBACK_SCHEME` and launch `<appId>/garrison.app.MainActivity`.
- iOS and macOS (`frontend/ios/`, `frontend/macos/`):
  - Define `GARRISON_APP_ID = dev.sideral.garrison` and `#include? "AppId.local.xcconfig"`
    in `ios/Runner/AppId.xcconfig` and `macos/Runner/Configs/AppId.xcconfig`.
  - Include `AppId.xcconfig` in the Apple xcconfig chains and reference
    `$(GARRISON_APP_ID)` (and `$(GARRISON_APP_ID).RunnerTests`) for
    `PRODUCT_BUNDLE_IDENTIFIER`.
  - Git-ignore `ios/Runner/AppId.local.xcconfig` and
    `macos/Runner/Configs/AppId.local.xcconfig`.
- Linux (`frontend/linux/CMakeLists.txt`): read `ENV{GARRISON_APP_ID}` for
  `APPLICATION_ID`, defaulting to `dev.sideral.garrison`.
- Windows (`frontend/windows/runner/Runner.rc`): use `garrison` / `Garrison contributors`
  in `CompanyName` and `LegalCopyright`.
- `frontend/Makefile`:
  - Add `APP_ID ?= dev.sideral.garrison` and `AUTH_CALLBACK_SCHEME ?= $(APP_ID)`.
  - Pass `GARRISON_APP_ID`, `GARRISON_AUTH_CALLBACK_SCHEME`, and
    `--dart-define=AUTH_CALLBACK_SCHEME=$(AUTH_CALLBACK_SCHEME)` to build/dev/e2e targets,
    and manage `AppId.local.xcconfig` for Apple builds without modifying tracked files.

## 4. Release pipeline and documentation

- `.github/workflows/release.yml`: accept optional repository variables
  `vars.GARRISON_APP_ID` and `vars.GARRISON_AUTH_CALLBACK_SCHEME` (defaulting to
  `dev.sideral.garrison` and `APP_ID` respectively) in the Android (APK and AAB), Linux,
  and macOS/iOS release jobs.
- Update `README.md`, `backend/AGENTS.md`, and `frontend/AGENTS.md` to document
  `APP_ID`, `AUTH_CALLBACK_SCHEME`, and `OIDC_NATIVE_REDIRECT_SCHEME`.

## 5. Verification

- Backend unit and integration tests (each seen failing before the implementation):
  - `config_test.go`: default scheme, valid custom reverse-domain schemes, rejected
    invalid/web/malformed schemes (without leaking values).
  - `oidc_redirect_test.go`: custom `NativeRedirectScheme` for code and error redirects.
  - `app_test.go`: black-box OIDC token-mode flow with a custom
    `OIDC_NATIVE_REDIRECT_SCHEME`.
- Frontend unit, widget, and platform-config checks (each seen failing before the
  implementation):
  - `app_config_test.dart`: default scheme, valid custom scheme, rejected invalid schemes.
  - `browser_session_sign_on_test.dart` and `sign_in_test.dart`: custom callback scheme
    wired from `AppConfig` through `BrowserSessionSingleSignOn`, rejecting answers on the
    default scheme when configured for another.
  - `checks_test.dart`: Android manifest uses `${authCallbackScheme}` with no other
    claimed scheme, `build.gradle.kts` uses `namespace = "garrison.app"` and wires
    `manifestPlaceholders["authCallbackScheme"]`, Apple xcconfig files declare
    `GARRISON_APP_ID` and optional local override.
- `xcodebuild -showBuildSettings` on macOS/iOS verifying default and overridden
  `PRODUCT_BUNDLE_IDENTIFIER`.
- Full gates: `make -C backend modern-go`, `make check`, and `make e2e` (when a container
  engine is available).
