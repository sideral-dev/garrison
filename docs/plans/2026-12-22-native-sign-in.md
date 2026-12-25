# Single sign-on outside the web

Outside the web, single sign-on ends with the browser handing a one-time code back to
the app. This plan replaces how that hand-over happens, so that the code reaches the app
that asked for it, and so that Linux and Windows can use single sign-on too. It changes
section 3 of `2026-12-19-flutter-frontend.md`.

## 1. The problem

The server used to redirect the browser to `garrison://auth/callback`, and the app listened
for that link. Any installed app can register the `garrison` scheme: the operating system
may then hand the link to it. PKCE keeps such an app from trading the code for a session,
but it can make sign-in fail, and nothing ties the link to the app that started the flow.
On Linux and Windows the scheme was not registered at all, so single sign-on was hidden.

## 2. Decisions

| Topic | Decision |
|---|---|
| Android | A browser session that returns the answer to the calling app only: an Auth Tab. Browsers without it fall back to a Custom Tab, whose answer arrives through the scheme below |
| iOS, macOS | `ASWebAuthenticationSession`: the system shows the provider's page and returns the answer to the app that opened it |
| Linux, Windows | The system browser, and a listener of the app on the loopback interface (`http://127.0.0.1:<port>/auth/callback`, RFC 8252 section 7.3). The port is free and chosen per attempt; the listener closes after one answer or when the attempt ends |
| Package | `flutter_web_auth_2` for Android, iOS and macOS. `app_links` is no longer needed |
| Scheme | The app's ID, `dev.sideral.garrison` (RFC 8252 section 7.1: a scheme in reverse-domain form, which only its owner should claim). `garrison://` is gone |
| PKCE | Unchanged, and still what protects the code: an S256 challenge at the start, the verifier at the exchange |
| No embedded web view | The provider's page is always shown by the system's browser, never by a view inside the app, which could read what is typed |

## 3. Contract

`GET /v1/auth/oidc/start` with `sessionMode=token`:

- Without `loopbackPort`, the server ends the flow by redirecting to
  `dev.sideral.garrison:/auth/callback?code=...` (or `?error=<code>`).
- With `loopbackPort` (an integer from 1024 to 65535), it redirects to
  `http://127.0.0.1:<port>/auth/callback?code=...` instead. The address is built by the
  server from the number: no client can name another host, scheme or path.
- `loopbackPort` with `sessionMode=cookie`, out of range or not an integer is a 400
  that names the parameter. In token mode `returnTo` is ignored.
- A failure returns to the same address as a code would, with `error=<code>` in place
  of `code`. The port is kept with the flow's state on the server, so nothing in the
  provider's answer or in a later request can move the redirect.

Nothing else changes: the code is single-use, short-lived, bound to the challenge, and
traded at `/v1/auth/session/exchange`.

## 4. App

- `SingleSignOn` keeps its shape (`available`, `start`, `results`, `dispose`), so the
  session code above it does not change. Its implementations by platform:
  - web: as before;
  - Android, iOS, macOS: the browser session of `flutter_web_auth_2`, confined to one
    file. The page is never shown in a web view. A person who closes the browser ends
    the attempt without an error on screen;
  - Linux, Windows: the app's own loopback listener (`dart:io`) and the system browser.
    It answers the browser with a short page that says the window can be closed, and
    accepts only `GET /auth/callback` on the port of the open attempt.
- An answer is accepted once, for the newest attempt, and only for the server that
  attempt was started with.
- The `garrison` scheme leaves the Android manifest and the Apple property lists. Android
  declares the package's callback activity for `dev.sideral.garrison` only (the Custom Tab
  fallback); Flutter's own deep-link routing stays off.
- The sign-in screen offers single sign-on on every platform when the server does.

## 5. What the package brings

- Android: `androidx.browser`, and a callback activity. iOS, macOS: a small plugin
  around `ASWebAuthenticationSession`.
- Linux, Windows: the package depends on a web view plugin (`desktop_webview_window`,
  WebKitGTK on Linux, WebView2 on Windows) for a mode the app does not use. It is
  linked all the same: building the Linux app needs the WebKitGTK and libsoup
  development files, running it needs both libraries, and the Windows build downloads
  the WebView2 SDK (pinned by SHA-256 in the plugin's build file).
- Its packages come from three publishers the repo did not use: `femtopedia.de`,
  `mixin.dev`, `sarkazein.xyz`.
- The Gradle verification file is rewritten for the new Android artifacts.

## 6. Tests

| Level | Checks |
|---|---|
| Go | The redirect target for each case: no port, a port, a port out of range, a port with cookie mode; the fuzzer covers the new parameter |
| Unit, app | The loopback listener: a free port, one answer, a wrong path, a second request, an attempt replaced by a newer one, closing on dispose. The browser-session service against a stand-in of the package: code, refusal, closed browser, an answer for another server |
| Architecture | `flutter_web_auth_2` is imported in one file |
| End-to-end | Linux desktop: single sign-on through Authelia with a stand-in registered as the system browser, ending signed in through the loopback listener. Android: a real Custom Tab launch and the real callback activity, with a stand-in on the host playing the device's browser and handing the final link over |
| Smoke, web | Unchanged |

## 7. Open points

- iOS and macOS are built nowhere yet, so their side is configuration that has not run.
- The Custom Tab fallback on Android still relies on the scheme, as every app with a
  browser without Auth Tabs does; PKCE covers it.
- The web view plugin on desktop is unused weight: the Linux app does not start
  without WebKitGTK (about 128 MB installed), and the Windows build downloads the
  WebView2 SDK. The package documents a way out, a `dependency_overrides` entry that
  replaces `flutter_web_auth_2_desktop_webview` with a stub; a stub kept in this
  repository would do it without a git dependency.
- An Auth Tab's direct return on Android is not covered by a test: the emulator's
  browser has no Auth Tabs, so the runs use the Custom Tab path.
