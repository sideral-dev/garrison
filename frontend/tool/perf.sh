#!/bin/sh
# Measures the app in profile mode on one device: its start-up, several times, and
# the frame times of its main flows. Called by `make perf-device` and
# `make perf-desktop`, which then compare the results with their budgets
# (tool/perf_check.dart).
#
#   tool/perf.sh android|linux <device id>
#
# It needs the device and nothing else: the app starts on its server screen, and the
# frame-time test (integration_test/perf_test.dart) scripts its own server.
# The results are in build/perf/<platform>/:
#   start-<n>/start_up_info.json     written by `flutter run --trace-startup`
#   integration_response_data.json   written by the driver of `flutter drive`
set -eu

platform="${1:?platform}"
device="${2:?device id}"
bin="${BIN:?}"
runs="${START_RUNS:-5}"
version="--dart-define=APP_VERSION=${APP_VERSION:-dev}"
out="build/perf/$platform"

# Nothing of an earlier run may be judged as this one's.
rm -rf "$out"
mkdir -p "$out"

# The Flutter tool starts the app, waits for its first frame, writes how long that
# took into the folder this variable names, and stops the app.
run=1
while [ "$run" -le "$runs" ]; do
  # The tool creates the file but not the folder.
  mkdir -p "$out/start-$run"
  FLUTTER_TEST_OUTPUTS_DIR="$out/start-$run" \
    "$bin/flutter" run --profile --trace-startup -d "$device" "$version"
  run=$((run + 1))
done

# Without the debug service proxy (DDS): the test reads its own garbage collections
# from the VM service, which takes one client.
FLUTTER_TEST_OUTPUTS_DIR="$out" \
  "$bin/flutter" drive --profile --no-dds \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/perf_test.dart \
  -d "$device" "$version"
