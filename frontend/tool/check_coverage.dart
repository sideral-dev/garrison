// Fails when the tests cover less of the hand-written code than the floor, or when a
// file of lib/ is loaded by no test at all.
//
//   dart run tool/check_coverage.dart <minimum percent> [lcov file]
//
// Counted: every line of lib/ except generated files. Reads the report that
// `flutter test --coverage` writes. That report only lists files a test loaded, so a
// file nothing imports would count as nothing instead of as uncovered: this tool looks
// for them itself.
import 'dart:io';

const generated = ['.g.dart', 'lib/l10n/app_localizations'];

/// Files the unit and widget tests cannot load, with what runs them instead.
const notLoadable = {
  // The entry point: it starts the real app with the real plugins.
  'lib/main.dart': 'make web-smoke',
  // Browser libraries do not load in the Dart VM.
  '_web.dart': 'make e2e',
};

void main(List<String> arguments) {
  final minimum = double.parse(arguments.first);
  final path = arguments.length > 1 ? arguments[1] : 'coverage/lcov.info';
  final report = Coverage.parse(File(path).readAsStringSync());

  final unloaded = unloadedFiles(report, {
    for (final entity in Directory('lib').listSync(recursive: true))
      if (entity is File && entity.path.endsWith('.dart'))
        entity.path.replaceAll(r'\', '/'): entity.readAsStringSync(),
  });
  if (unloaded.isNotEmpty) {
    stderr.writeln('frontend: no test loads:');
    for (final file in unloaded) {
      stderr.writeln('  $file');
    }
    stderr.writeln('Add tests for them.');
    exitCode = 1;
  }

  stdout.writeln(
    'coverage ${report.percent.toStringAsFixed(1)}% of ${report.found} lines '
    '(floor ${minimum.toStringAsFixed(0)}%)',
  );
  if (report.percent >= minimum) return;

  stderr.writeln('frontend: coverage is below the floor. Least covered files:');
  final worst = report.files.entries.toList()
    ..sort((a, b) => b.value.missed.compareTo(a.value.missed));
  for (final MapEntry(key: file, value: lines) in worst.take(10)) {
    if (lines.missed == 0) break;
    stderr.writeln('  ${lines.missed.toString().padLeft(4)} lines  $file');
  }
  stderr.writeln('Add tests; do not lower COVERAGE_MIN.');
  exitCode = 1;
}

/// The hand-written files of [sources] (path to content) that no test loads,
/// [notLoadable] ones aside.
///
/// A file is loaded when [report] lists it, or when a listed file imports it: the
/// report leaves out files without a line to execute, such as a list of constants.
List<String> unloadedFiles(Coverage report, Map<String, String> sources) {
  final imported = {
    for (final MapEntry(key: file, value: source) in sources.entries)
      if (report.files.containsKey(file))
        for (final match in _import.allMatches(source)) 'lib/${match[1]}',
  };
  return [
    for (final file in sources.keys.toList()..sort())
      if (!report.files.containsKey(file) &&
          !imported.contains(file) &&
          !generated.any(file.contains) &&
          !notLoadable.keys.any(file.endsWith))
        file,
  ];
}

final _import = RegExp(r"'package:garrison/([^']+)'");

/// Lines found and hit in one file.
final class const FileCoverage(final int found, final int hit) {
  int get missed => found - hit;
}

/// An lcov report, without generated files.
final class const Coverage(final Map<String, FileCoverage> files) {
  factory parse(String lcov) {
    final files = <String, FileCoverage>{};
    String? file;
    var found = 0;
    var hit = 0;
    for (final line in lcov.split('\n')) {
      if (line.startsWith('SF:')) {
        file = line.substring(3);
        found = 0;
        hit = 0;
      } else if (line.startsWith('DA:')) {
        found++;
        if (!line.endsWith(',0')) hit++;
      } else if (line == 'end_of_record' && file != null) {
        if (!generated.any(file.contains)) {
          files[file] = FileCoverage(found, hit);
        }
        file = null;
      }
    }
    return Coverage(files);
  }

  int get found => files.values.fold(0, (sum, file) => sum + file.found);

  int get hit => files.values.fold(0, (sum, file) => sum + file.hit);

  double get percent => found == 0 ? 0 : hit * 100 / found;
}
