---
name: debug-failure
description: Find the cause of a failing garrison test, check, e2e run or API error from its trace ID, logs and artefacts before changing code. Use when anything fails and the cause is not obvious from the first error line.
---

# Debug a failure

Read the evidence first; do not guess.

1. **Read the first failure**, not the last line. Every `make` target prints the fix for
   its own gate (for example "run `make generate`").
2. **Get the trace ID.** Every API error carries one: the `Trace-Id` response header,
   `traceId` in the problem body, `trace_id` in the API's log lines. The end-to-end
   tests and the e2e log check print it as `debug with: make trace ID=<id>`; the app's
   failure screen shows it as "Reference".
3. **Read the trace**: `make trace ID=<id>` prints its spans (app, API, Valkey, SQL)
   and log lines from the local telemetry stack (`make up`). Grafana with the same data:
   http://localhost:3000 (Explore: Tempo for traces, Loki for logs).
4. **Logs without a trace**: `make logs SERVICE=<name>` (`backend-e2e`, `postgres`,
   `valkey`, `authelia`, ...). `make ps` shows which services are healthy.
5. **By kind of failure**:
   - Go test: rerun only it, `cd backend && go test ./internal/<pkg> -run '^TestName$' -count=1 -v`.
     Flaky: `-count=20 -race`. Integration tests need a container engine (`make doctor`).
   - Flutter test: rerun only it, `cd frontend && ../.bin/flutter test test/<file>
     --plain-name '<test name>'`. The full output of the last run is `frontend/test.log`.
     A failure in "every text on screen comes from the translations" names the literal
     to move into the ARB files.
   - End-to-end: `frontend/e2e-js.log` and `frontend/e2e-wasm.log` (one per compiler)
     have each failure with its expectation; the browser side is in
     `frontend/chromedriver.log`, and the API's log of a failed `make e2e` in
     `e2e-api.log`. Run the suite alone with `make -C frontend e2e` while the e2e stack
     is up. A test that fails on one compiler only is about what differs between them:
     integers, or browser libraries. `make -C frontend web-smoke` checks the release
     build (which compiler the browser got, CSP, single sign-on, blocked storage) and
     prints what the browser logged.
   - An error nobody caught: the app writes it to the device's log as `[framework]`,
     `[platform]` or `[zone] ...` with its stack (browser console, `adb logcat`, the
     terminal of `make dev-*`). Once the signed-in person opted in to diagnostics, it
     also goes through the API (`POST /v1/diagnostics/errors`) to the local GlitchTip:
     http://localhost:8010, project `garrison` (password in
     `deploy/compose/.generated/glitchtip-password`). The tag `source` says which net
     caught it.
   - Boxes instead of letters on the web: a fallback font did not load. The browser
     console names it; `make -C frontend fonts` fills `web/fallback-fonts/`.
   - The e2e API logged an error: the log check prints the line and its trace ID.
   - The e2e API does not start: `e2e-stack.log`, then `make logs SERVICE=backend-e2e`.
     `WEB_DIR "/web" has no index.html` means `frontend/build/web-release` was not built when
     the stack started (`make -C frontend build-web`).
   - A file of the web build is missing or wrong on http://localhost:18080:
     `curl -sI http://localhost:18080/<file>` shows what the API answers. Requests for
     files are not logged or traced; `reading a web file failed` in the API's log names
     a file it could not read.
   - A span or an error report of the app did not arrive (`/v1/diagnostics/...`): the
     status says why. `403`: the user has not opted in. `404`: the API has no target
     for that kind (`DIAGNOSTICS_TRACES_URL`, `DIAGNOSTICS_ERRORS_DSN`). `400`: the
     body; the API's log has `diagnostics relay refused` with the `reason`. `503`: the
     target; the log has `request failed` with `the <kind> target answered <status>`
     or `could not be reached`, and `make trace ID=<id>` shows the outbound `POST`.
   - API fuzzer (`make api-fuzz`): `api-fuzz.log` has each failure with its check
     (`ST...`), the answer and a `curl` line that sends the request again. The log
     ends with the run's seed; `API_FUZZ_SEED=<seed> make api-fuzz` starts from the
     same requests (Schemathesis adapts to the answers, so a replay can find a sibling
     of the failure instead). `ST201` with a `431` (or an undeclared `413`): a size limit
     answered before the validator did (`backend/AGENTS.md`, "Limits").
   - Load test (`make load-test`): `load-test.log` has k6's summary; a line with `✗` is
     the budget that was passed, with the measured value. Find what got slower with
     `make -C backend bench-compare`, which names the benchmark and the metric.
   - Benchmarks: `backend/reports/bench-compare.txt` has the table of the last
     comparison, `bench-base.txt` and `bench.txt` the raw runs of each side. Rerun one
     with `make -C backend bench-compare BENCH='<name>'`; a time that moves on a busy
     machine and an allocation count that does not is noise.
   - The API leaked a goroutine (leak check after `make e2e`, `api-fuzz`, `load-test`):
     the stack printed is where the goroutine is blocked for ever; the code that started
     it must give it a way to end. While the e2e stack is up,
     `scripts/api-leak-check.sh` asks again.
   - Contract violation (a test says the response does not match the spec): fix the
     server or, if the spec is wrong, the spec first (`add-endpoint` skill).
   - A widget does not behave as the code says: with the Dart and Flutter MCP server,
     `launch_app`, then `get_widget_tree` and `get_runtime_errors` on the running app.
   - Layout overflow: skill `frontend/.agents/skills/flutter-fix-layout-issues`.
   - Android: `adb logcat '*:E' flutter:V`.
   - Kubernetes: `make k8s-check` names the rule; `make k8s-smoke` prints pod events and logs.
6. **Fix**: a bug fix starts with a test that fails for the same reason, then the code
   change. Never loosen a check, add a retry or a sleep to make a failure go away.
