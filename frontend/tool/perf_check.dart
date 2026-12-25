// Compares what a performance run measured with its budgets.
//
//   dart run tool/perf_check.dart <platform> <directory> <BUDGET>=<milliseconds>...
//
// `make perf-device` and `make perf-desktop` call it after their run. The directory
// holds what the Flutter tools wrote:
// - `start-<n>/start_up_info.json`, one per `flutter run --profile --trace-startup`:
//   the time from the engine's start to the first frame;
// - `integration_response_data.json` from `flutter drive --profile` of
//   `integration_test/perf_test.dart`: the build and raster time of every frame.
// Each budget is named as the Makefile names it, so a failure says which one it is.
// Every measure needs its budget: one that is not given is an error, not a pass.
import 'dart:convert';
import 'dart:io';

/// What is measured, with the start of the name of its budget in the Makefile.
enum const Measure(final String budget, final String label) {
  start('START_BUDGET_MS', 'start, to the first frame on screen (median)'),
  buildP90('FRAME_BUILD_P90_BUDGET_MS', 'frame build time, 90th percentile'),
  buildP99('FRAME_BUILD_P99_BUDGET_MS', 'frame build time, 99th percentile'),
  rasterP90('FRAME_RASTER_P90_BUDGET_MS', 'frame raster time, 90th percentile'),
  rasterP99('FRAME_RASTER_P99_BUDGET_MS', 'frame raster time, 99th percentile'),
}

/// The key `watchPerformance` reports under in `integration_test/perf_test.dart`.
const framesKey = 'frames';

void main(List<String> arguments) {
  exitCode = runPerfCheck(arguments, out: stdout, err: stderr);
}

/// Checks the run that [arguments] name, prints to [out] what it measured and to
/// [err] what is wrong, and returns the exit code.
int runPerfCheck(
  List<String> arguments, {
  required StringSink out,
  required StringSink err,
}) {
  if (arguments.length < 3) {
    err.writeln(
      'usage: dart run tool/perf_check.dart <platform> <directory> '
      '<BUDGET>=<milliseconds>...',
    );
    return 64;
  }
  final [platform, directory, ...budgetArguments] = arguments;
  try {
    final budgets = parseBudgets(budgetArguments);
    final root = Directory(directory);
    final starts = [
      for (final entity in root.existsSync() ? root.listSync() : <Never>[])
        if (entity is Directory)
          if (File('${entity.path}/start_up_info.json') case final file
              when file.existsSync())
            file.readAsStringSync(),
    ];
    final frames = File('${root.path}/integration_response_data.json');
    if (starts.isEmpty || !frames.existsSync()) {
      throw FormatException(
        '$directory holds no start-up trace or no frame times: the run did not '
        'finish',
      );
    }
    final report = checkPerformance(
      platform: platform,
      startUpInfos: starts,
      responseData: frames.readAsStringSync(),
      budgets: budgets,
    );
    report.lines.forEach(out.writeln);
    if (report.problems.isEmpty) return 0;
    for (final problem in report.problems) {
      err.writeln('frontend: $problem');
    }
    err.writeln(
      'Find what got slower: a regression is fixed, not budgeted. Raising a budget '
      'needs operator approval.',
    );
    return 1;
  } on FormatException catch (error) {
    err.writeln('frontend: perf check: ${error.message}');
    return 1;
  }
}

/// A budget as the Makefile passes it: its full name there, and its value.
typedef Budget = ({String name, double milliseconds});

/// Reads `NAME=milliseconds` arguments: exactly one budget for every [Measure].
Map<Measure, Budget> parseBudgets(List<String> arguments) {
  final budgets = <Measure, Budget>{};
  for (final argument in arguments) {
    final [name, ...value] = argument.split('=');
    final measure = Measure.values
        .where((measure) => name.startsWith(measure.budget))
        .firstOrNull;
    final milliseconds = double.tryParse(value.join('='));
    if (measure == null || milliseconds == null || milliseconds <= 0) {
      throw FormatException('"$argument" is not a budget in milliseconds');
    }
    if (budgets.containsKey(measure)) {
      throw FormatException('two budgets for the ${measure.label}');
    }
    budgets[measure] = (name: name, milliseconds: milliseconds);
  }
  for (final measure in Measure.values) {
    if (!budgets.containsKey(measure)) {
      throw FormatException(
        'no ${measure.budget}... budget: the ${measure.label} would go unchecked',
      );
    }
  }
  return budgets;
}

/// The lines to print about a run, and what is over its budget.
///
/// [startUpInfos] are the `start_up_info.json` files of the start-up runs,
/// [responseData] the `integration_response_data.json` of the frame-time run.
({List<String> lines, List<String> problems}) checkPerformance({
  required String platform,
  required List<String> startUpInfos,
  required String responseData,
  required Map<Measure, Budget> budgets,
}) {
  final starts = [for (final info in startUpInfos) _firstFrame(info)]..sort();
  final frames = switch (jsonDecode(responseData)) {
    {framesKey: final Map<String, Object?> frames} => frames,
    _ => throw const FormatException(
      'the frame-time run reported no frame times: did the test pass?',
    ),
  };
  final frameCount = _number(frames, 'frame_count');
  if (frameCount < 100) {
    throw FormatException(
      'the frame-time run drew ${frameCount.round()} frames: too few to judge',
    );
  }
  final measured = {
    // The median: one slow start on a busy machine does not decide.
    Measure.start: starts[starts.length ~/ 2],
    Measure.buildP90: _number(
      frames,
      '90th_percentile_frame_build_time_millis',
    ),
    Measure.buildP99: _number(
      frames,
      '99th_percentile_frame_build_time_millis',
    ),
    Measure.rasterP90: _number(
      frames,
      '90th_percentile_frame_rasterizer_time_millis',
    ),
    Measure.rasterP99: _number(
      frames,
      '99th_percentile_frame_rasterizer_time_millis',
    ),
  };

  String average(String what) =>
      _milliseconds(_number(frames, 'average_frame_${what}_time_millis'));
  String worst(String what) =>
      _milliseconds(_number(frames, 'worst_frame_${what}_time_millis'));
  final startLine =
      'perf $platform: ${starts.length} starts took '
      '${starts.map(_milliseconds).join(', ')} ms to the first frame on screen';
  final frameLine =
      'perf $platform: ${frameCount.round()} frames; build ${average('build')} '
      'ms on average, ${worst('build')} ms at worst; raster '
      '${average('rasterizer')} ms on average, ${worst('rasterizer')} ms at '
      'worst';
  final lines = [startLine, frameLine];
  final problems = <String>[];
  for (final MapEntry(key: measure, value: value) in measured.entries) {
    final budget = budgets[measure];
    if (budget == null) {
      throw FormatException('no budget for the ${measure.label}');
    }
    lines.add(
      'perf $platform: ${measure.label} ${_milliseconds(value)} ms (budget '
      '${_milliseconds(budget.milliseconds)} ms, ${budget.name})',
    );
    if (value > budget.milliseconds) {
      problems.add(
        'the $platform app\'s ${measure.label} is ${_milliseconds(value)} ms, '
        'over the budget of ${_milliseconds(budget.milliseconds)} ms '
        '(${budget.name} in frontend/Makefile).',
      );
    }
  }
  return (lines: lines, problems: problems);
}

/// The time from the engine's start to the first frame on screen, in milliseconds,
/// from a `start_up_info.json` of the Flutter tool.
double _firstFrame(String startUpInfo) => switch (jsonDecode(startUpInfo)) {
  {'timeToFirstFrameRasterizedMicros': final num micros} when micros > 0 =>
    micros / 1000,
  _ => throw const FormatException(
    'a start-up trace does not say when the first frame was on screen',
  ),
};

double _number(Map<String, Object?> frames, String key) =>
    switch (frames[key]) {
      final num value => value.toDouble(),
      _ => throw FormatException('the frame times lack `$key`'),
    };

String _milliseconds(double value) =>
    value >= 100 ? value.round().toString() : value.toStringAsFixed(1);
