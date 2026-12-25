// Fails when a dependency in pubspec.yaml is not pinned to one exact version.
//
//   dart run tool/check_pins.dart         checks
//   dart run tool/check_pins.dart --pin   first turns `^1.2.3` into `1.2.3`
//
// With exact versions, an update is always a reviewed change to pubspec.yaml and
// pubspec.lock together (Renovate opens it once the release is 7 days old).
import 'dart:io';

import 'package:yaml/yaml.dart';

void main(List<String> arguments) {
  final pubspec = File('pubspec.yaml');
  if (arguments.contains('--pin')) {
    pubspec.writeAsStringSync(pinned(pubspec.readAsStringSync()));
  }
  final problems = unpinned(pubspec.readAsStringSync());
  if (problems.isEmpty) return;
  stderr.writeln('frontend: dependencies that are not pinned exactly:');
  for (final problem in problems) {
    stderr.writeln('  $problem');
  }
  stderr.writeln('Write the exact version, for example `http: 1.7.0`.');
  exitCode = 1;
}

final _exact = RegExp(r'^\d+\.\d+\.\d+([-+][0-9A-Za-z.+-]+)?$');

/// The dependencies of [pubspec] that are not an exact version or an SDK package.
List<String> unpinned(String pubspec) {
  final document = loadYaml(pubspec) as YamlMap;
  final problems = <String>[];
  for (final section in const ['dependencies', 'dev_dependencies']) {
    final entries = document[section];
    if (entries is! YamlMap) continue;
    for (final MapEntry(key: name, value: constraint) in entries.entries) {
      final ok = switch (constraint) {
        final String version => _exact.hasMatch(version),
        // Packages that ship with the pinned Flutter SDK.
        YamlMap(keys: final keys) => keys.length == 1 && keys.single == 'sdk',
        _ => false,
      };
      if (!ok) problems.add('$section: $name: ${constraint ?? 'any'}');
    }
  }
  if (document['dependency_overrides'] != null) {
    problems.add('dependency_overrides is not allowed');
  }
  return problems;
}

final _caret = RegExp(
  r'''^(  \w+: )["']?\^(\d+\.\d+\.\d+[^\s"']*)["']?$''',
  multiLine: true,
);

/// [pubspec] with every caret constraint replaced by the version it names, which is
/// the one `pub add` just resolved.
String pinned(String pubspec) =>
    pubspec.replaceAllMapped(_caret, (match) => '${match[1]}${match[2]}');
