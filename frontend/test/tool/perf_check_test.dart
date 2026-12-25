import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/perf_check.dart';

void main() {
  const budgetArguments = [
    'START_BUDGET_MS_ANDROID=3000',
    'FRAME_BUILD_P90_BUDGET_MS_ANDROID=12',
    'FRAME_BUILD_P99_BUDGET_MS_ANDROID=40',
    'FRAME_RASTER_P90_BUDGET_MS_ANDROID=16.5',
    'FRAME_RASTER_P99_BUDGET_MS_ANDROID=60',
  ];

  String startUp(int rasterizedMicros) => jsonEncode({
    'engineEnterTimestampMicros': 1000,
    'timeToFrameworkInitMicros': 200000,
    'timeToFirstFrameMicros': rasterizedMicros - 50000,
    'timeToFirstFrameRasterizedMicros': rasterizedMicros,
  });

  String frames({
    num buildP90 = 4.2,
    num buildP99 = 11,
    num rasterP90 = 6.5,
    num rasterP99 = 20,
    int count = 900,
  }) => jsonEncode({
    framesKey: {
      'average_frame_build_time_millis': 2.1,
      '90th_percentile_frame_build_time_millis': buildP90,
      '99th_percentile_frame_build_time_millis': buildP99,
      'worst_frame_build_time_millis': 31.4,
      'average_frame_rasterizer_time_millis': 3.3,
      '90th_percentile_frame_rasterizer_time_millis': rasterP90,
      '99th_percentile_frame_rasterizer_time_millis': rasterP99,
      'worst_frame_rasterizer_time_millis': 120.6,
      'frame_count': count,
    },
  });

  ({List<String> lines, List<String> problems}) check({
    List<String>? starts,
    String? responseData,
    List<String> budgets = budgetArguments,
  }) => checkPerformance(
    platform: 'android',
    startUpInfos:
        starts ?? [startUp(900000), startUp(2600000), startUp(1100000)],
    responseData: responseData ?? frames(),
    budgets: parseBudgets(budgets),
  );

  group('budgets', () {
    test('each measure gets the budget whose name starts as the Makefile '
        'writes it', () {
      final budgets = parseBudgets(budgetArguments);

      expect(budgets.keys, Measure.values);
      expect(budgets[Measure.start], (
        name: 'START_BUDGET_MS_ANDROID',
        milliseconds: 3000.0,
      ));
      expect(budgets[Measure.rasterP90]?.milliseconds, 16.5);
    });

    test('a measure without a budget is refused: it would go unchecked', () {
      for (final missing in budgetArguments) {
        expect(
          () => parseBudgets([...budgetArguments]..remove(missing)),
          throwsFormatException,
          reason: missing,
        );
      }
    });

    for (final bad in [
      'START_BUDGET_MS_ANDROID=',
      'START_BUDGET_MS_ANDROID=fast',
      'START_BUDGET_MS_ANDROID=0',
      'START_BUDGET_MS_ANDROID=-5',
      'APK_BUDGET_KB=30000',
      'START_BUDGET_MS_ANDROID',
    ]) {
      test('"$bad" is refused', () {
        expect(
          () => parseBudgets([...budgetArguments.skip(1), bad]),
          throwsFormatException,
        );
      });
    }

    test('the same budget twice is refused', () {
      expect(
        () => parseBudgets([...budgetArguments, 'START_BUDGET_MS_LINUX=9']),
        throwsFormatException,
      );
    });
  });

  test('a run within its budgets passes, and prints what it measured', () {
    final report = check();

    expect(report.problems, isEmpty);
    expect(
      report.lines.join('\n'),
      '''
perf android: 3 starts took 900, 1100, 2600 ms to the first frame on screen
perf android: 900 frames; build 2.1 ms on average, 31.4 ms at worst; raster 3.3 ms on average, 121 ms at worst
perf android: start, to the first frame on screen (median) 1100 ms (budget 3000 ms, START_BUDGET_MS_ANDROID)
perf android: frame build time, 90th percentile 4.2 ms (budget 12.0 ms, FRAME_BUILD_P90_BUDGET_MS_ANDROID)
perf android: frame build time, 99th percentile 11.0 ms (budget 40.0 ms, FRAME_BUILD_P99_BUDGET_MS_ANDROID)
perf android: frame raster time, 90th percentile 6.5 ms (budget 16.5 ms, FRAME_RASTER_P90_BUDGET_MS_ANDROID)
perf android: frame raster time, 99th percentile 20.0 ms (budget 60.0 ms, FRAME_RASTER_P99_BUDGET_MS_ANDROID)
'''
          .trim(),
    );
  });

  test('the start is judged by the median: one slow start does not decide, two '
      'do', () {
    expect(
      check(starts: [startUp(900000), startUp(9000000), startUp(1000000)])
          .problems,
      isEmpty,
    );
    expect(
      check(starts: [startUp(900000), startUp(9000000), startUp(8000000)])
          .problems,
      [
        contains(
          'first frame on screen (median) is 8000 ms, over the budget of 3000 '
          'ms (START_BUDGET_MS_ANDROID in frontend/Makefile).',
        ),
      ],
    );
  });

  for (final (name, data, budget) in [
    (
      'build, 90th',
      frames(buildP90: 12.1),
      'FRAME_BUILD_P90_BUDGET_MS_ANDROID',
    ),
    ('build, 99th', frames(buildP99: 41), 'FRAME_BUILD_P99_BUDGET_MS_ANDROID'),
    (
      'raster, 90th',
      frames(rasterP90: 17),
      'FRAME_RASTER_P90_BUDGET_MS_ANDROID',
    ),
    (
      'raster, 99th',
      frames(rasterP99: 61),
      'FRAME_RASTER_P99_BUDGET_MS_ANDROID',
    ),
  ]) {
    test('frames over the budget fail and name it: $name', () {
      final report = check(responseData: data);

      expect(report.problems, [contains('($budget in frontend/Makefile)')]);
    });
  }

  test('a value at its budget passes', () {
    expect(check(responseData: frames(buildP90: 12)).problems, isEmpty);
  });

  group('a run that measured nothing is a failure, not a pass:', () {
    test('no frame times in what the test reported', () {
      expect(() => check(responseData: '{}'), throwsFormatException);
      expect(
        () => check(responseData: '{"frames": {"frame_count": 500}}'),
        throwsFormatException,
      );
    });

    test('too few frames to speak of a percentile', () {
      expect(
        () => check(responseData: frames(count: 40)),
        throwsFormatException,
      );
    });

    test('a start-up trace without a first frame', () {
      expect(
        () => check(starts: ['{"engineEnterTimestampMicros": 5}']),
        throwsFormatException,
      );
    });
  });

  group('from the command line', () {
    late Directory root;

    late StringBuffer out;
    late StringBuffer err;

    int run(List<String> budgets) =>
        runPerfCheck(['linux', root.path, ...budgets], out: out, err: err);

    setUp(() {
      out = StringBuffer();
      err = StringBuffer();
      root = Directory.systemTemp.createTempSync('garrison-perf');
      addTearDown(() => root.deleteSync(recursive: true));
      for (final (index, micros) in [800000, 950000, 700000].indexed) {
        File('${root.path}/start-$index/start_up_info.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(startUp(micros));
      }
      File('${root.path}/integration_response_data.json')
          .writeAsStringSync(frames());
    });

    test('a run within its budgets prints its numbers and succeeds', () {
      expect(run(budgetArguments), 0, reason: '$err');
      expect('$out', contains('3 starts took 700, 800, 950 ms'));
      expect('$err', isEmpty);
    });

    test('a run over a budget fails, names the budget and says who may raise '
        'it', () {
      expect(run([...budgetArguments.skip(1), 'START_BUDGET_MS_LINUX=1']), 1);
      // The numbers are printed all the same.
      expect('$out', contains('3 starts took'));
      expect(
        '$err',
        allOf(
          contains('over the budget of 1.0 ms (START_BUDGET_MS_LINUX in'),
          contains('Raising a budget needs operator approval.'),
        ),
      );
    });

    test('a run that left no results fails', () {
      File('${root.path}/integration_response_data.json').deleteSync();

      expect(run(budgetArguments), 1);
      expect('$err', contains('the run did not finish'));
    });

    test('a budget that is missing fails before anything is judged', () {
      expect(run(budgetArguments.skip(1).toList()), 1);
      expect('$err', contains('would go unchecked'));
      expect('$out', isEmpty);
    });

    test('too few arguments are answered with the usage', () {
      expect(runPerfCheck(const ['linux'], out: out, err: err), 64);
      expect('$err', contains('usage:'));
    });
  });
}
