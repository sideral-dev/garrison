# Performance baseline

A change that makes the API or the app slower is seen before it is merged. Every
number is compared on the same machine in the same run, or against a budget kept in a
Makefile, so the result does not depend on who runs it.

## 1. API benchmarks

- `Benchmark...` functions (with `b.Loop()`) sit next to the code they measure, in
  `_test.go` files. They cover what every request pays for: the middleware chain around
  a trivial handler, request validation against the OpenAPI document, reading and
  writing JSON bodies, problem responses, the rate limiter, the session token (create,
  hash, look up) and reading the client address. Password hashing has one benchmark, so
  a change of its cost parameters shows.
- Benchmarks that need Postgres or Valkey use `internal/testenv` and are skipped with
  `-short`.
- `make -C backend bench` runs them (`-run '^$' -bench . -benchmem`, `BENCH_COUNT`
  times, default 10, one package at a time) and writes `backend/reports/bench.txt`.
  `BENCH` narrows the pattern; `BENCH_FLAGS=-short` leaves out the ones that need a
  container.
- A benchmark on Valkey opens the client's connections before it measures: the client
  opens each of its connections on first use, which would otherwise show as
  allocations of a random number of iterations.
- `make -C backend bench-compare` answers "did this change make it slower?":
  it runs the benchmarks of the base (`BASE`, default the merge base with
  `origin/main`, in a temporary git worktree) and of the working tree, one after the
  other on this machine, and compares them with `benchstat`. It fails when a benchmark
  that exists on both sides is slower or allocates more by over `BENCH_MAX_REGRESSION`
  percent (default 10) with statistical significance. New and removed benchmarks are
  listed, not judged. Without a base (no `origin/main` yet) it says so and runs `bench`.
- `BENCH_GATE` names what is judged: `time`, `allocations`, or both (the default).
- It is not part of `make check`: it takes minutes and needs a quiet machine, because
  the two sides run one after the other. On a busy machine a time verdict means little;
  allocations are exact everywhere. On pull requests CI runs it with
  `BENCH_GATE=allocations`; times are printed.
- `benchstat` (`golang.org/x/perf`) has no tagged release: it is pinned by
  pseudo-version in `tools.mk` and bumped by hand.

## 2. API load test

- `make load-test` starts the fresh e2e stack (as `make api-fuzz` does) and runs k6
  (`docker.io/grafana/k6`, pinned by tag and digest, usage reporting off) on the compose
  network against the API container.
- The script is `backend/loadtest/api.js`. Scenarios run at a constant arrival rate, so
  a slow server cannot hide behind fewer requests: health, the sign-in methods, the
  current user with a session (the path of every signed-in request: Valkey, Postgres),
  and password sign-in at a low rate (argon2 is meant to be slow).
- Budgets are k6 thresholds, read from `LOAD_*` variables in the root Makefile: failed
  requests, dropped iterations, and the 95th and 99th percentile of each scenario.
  They are set from measured values with headroom, like the web size budgets; raising
  one needs operator approval.
- k6 runs with its usage report and its extension look-up off, so it contacts the API
  container and nothing else.
- The summary goes to `load-test.log`. After the run the API log check (no 5xx, no
  panic) and the goroutine leak check (section 3) run. In CI it is a job of its own.
- The numbers of a laptop and of a CI runner differ. The budgets catch a gross
  regression anywhere; `bench-compare` is the precise tool.

## 3. Goroutine leaks

- The e2e API container listens for pprof on its debug address, published on the
  loopback interface of the host only.
- `scripts/api-leak-check.sh` reads `/debug/pprof/goroutineleak?debug=1` (Go 1.27) and
  fails, printing the stacks, when the runtime found a goroutine that can never run
  again, and also when the profile cannot be read, so a stack without the debug address
  cannot pass unnoticed. `make e2e`, `make api-fuzz` and `make load-test` call it after
  their run.
- Unit and integration tests keep `goleak`.

## 4. The app

The web build has size budgets and a start-up budget (`2026-12-19-flutter-frontend.md`).
Android and the desktop get the same three measures:

| Measure | How | Budget |
|---|---|---|
| Size | The release APKs, split per ABI, since that file is what one device installs (`make -C frontend build-android`), and the release Linux bundle (`build-linux`) | `APK_BUDGET_KB` for each APK, `LINUX_BUNDLE_BUDGET_KB` |
| Start-up | `flutter run --profile --trace-startup` on the device: time to the first frame on screen, the median of `START_RUNS` (5) starts, because single starts vary widely | `START_BUDGET_MS_<PLATFORM>` |
| Frame times | `integration_test/perf_test.dart` in profile mode drives every screen and dialog three times inside `watchPerformance` and reports build and raster times | 90th and 99th percentile: `FRAME_BUILD_P90_BUDGET_MS_<PLATFORM>` and the like |

- `make -C frontend perf-device` (Android) and `perf-desktop` (Linux) run start-up and
  frame times; the size budgets are part of the build targets.
- The frame-time test talks to a scripted server inside the test and keeps its stores
  in memory: it needs the device and nothing else, and measures the app alone.
- A run with too few frames, a missing budget or a missing result fails; it never
  passes for lack of data.
- No screen has a long list yet. The first one gets a scroll in that test.
- The web has no frame-time run: from inside the page only the hand-over to the
  browser's own drawing is visible.
- An emulator and a container are slower and noisier than a phone or a desktop. The
  budgets are set from what they measure, with headroom, and catch a gross regression;
  a claim about real speed is measured in profile mode on a real device.
- Raising a budget needs operator approval.

## 5. When to run what

- After implementing a feature or changing a hot path of the API:
  `make -C backend bench-compare` and `make load-test`. After a change to the app's
  start-up, navigation or a list: `perf-device` or `perf-desktop`.
- The report of the change states the result. A regression is fixed, or explained to
  the operator before the change is called done.
- A new endpoint gets a scenario in the load test when users call it often, and a
  benchmark when it adds work to every request.

## 6. Not included

- Profile-guided optimisation: it needs a CPU profile of production-like load. The
  load test is the first step towards one.
- Soak and stress tests (hours, or beyond the breaking point).
