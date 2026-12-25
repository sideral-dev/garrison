# WebAssembly on Safari and Firefox

## Goal

Enable Flutter's WebAssembly (`dart2wasm` / `skwasm`) build on Safari (26.2+) and
Firefox (147+) alongside Chromium browsers, while preserving automatic JavaScript
fallback for older browsers and engines without the required WebAssembly features.

## Design

- Configure `wasmAllowList` in `frontend/web/flutter_bootstrap.js` inside
  `_flutter.loader.load({ config: ... })` with `blink: true`, `webkit: true`, and
  `gecko: true`.
- Keep the existing release build flags (`--wasm --no-web-resources-cdn
  --web-content-hash --no-deprecated-js-interop`), cross-origin isolation headers
  (COOP/COEP/CORP), `application/wasm` media type, and `'wasm-unsafe-eval'` CSP
  directive unchanged.
- Add a check in `frontend/test/tool/checks_test.dart` asserting that
  `frontend/web/flutter_bootstrap.js` enables `blink`, `webkit`, and `gecko` in
  `wasmAllowList`.
- Update `frontend/AGENTS.md`, `frontend/Makefile`, and `frontend/tool/web_smoke.dart`
  comments to reflect the expanded browser support.

## Risks and open points

- Automated end-to-end (`make e2e`) and smoke (`make -C frontend web-smoke`) suites run
  in Chrome only; WebAssembly execution on Safari (26.2+) and Firefox (147+) is not
  exercised in CI.
