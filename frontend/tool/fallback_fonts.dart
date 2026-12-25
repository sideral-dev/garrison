// Puts the fonts Flutter's web engine falls back to next to the app, so the app serves
// them itself.
//
//   dart run tool/fallback_fonts.dart <flutter sdk>          downloads what is missing
//   dart run tool/fallback_fonts.dart <flutter sdk> --lock   rewrites web_fonts.lock
//
// The app bundles Roboto, which covers Latin, Greek and Cyrillic. For any other script,
// and for emoji, the engine downloads a font when text first needs it: by default from
// fonts.gstatic.com, which the app's Content-Security-Policy forbids. `web/
// flutter_bootstrap.js` points the engine at `fallback-fonts/` on the app's own origin
// instead, and this tool fills that folder (git-ignored, about 35 MB in 727 files; a
// browser fetches a file only when it shows text that needs it).
//
// Which fonts: the list compiled into the pinned Flutter SDK. Each file is pinned by
// SHA-256 in `web_fonts.lock`. When a Flutter update changes the list, this tool says
// so; `--lock` then downloads the new list and rewrites the lock file, for review.
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

const lockPath = 'web_fonts.lock';
const fontsDirectory = 'web/fallback-fonts';
const _engineList =
    'engine/src/flutter/lib/web_ui/lib/src/engine/font_fallback_data.dart';
final _source = Uri.parse('https://fonts.gstatic.com/s/');

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty) {
    stderr.writeln(
      'usage: dart run tool/fallback_fonts.dart <flutter sdk> [--lock]',
    );
    exitCode = 64;
    return;
  }
  final wanted = fontPaths(
    File('${arguments.first}/$_engineList').readAsStringSync(),
  );
  final client = http.Client();
  try {
    if (arguments.contains('--lock')) {
      final lock = <String, String>{};
      await _each(wanted, (path) async {
        lock[path] = sha256.convert(await _fetch(client, path)).toString();
      });
      File(lockPath).writeAsStringSync(formatLock(lock));
      stdout.writeln(
        'wrote $lockPath: ${lock.length} fonts. Review the change.',
      );
      return;
    }

    final lock = parseLock(File(lockPath).readAsStringSync());
    final problems = listDifference(wanted, lock.keys.toSet());
    if (problems.isNotEmpty) {
      stderr
        ..writeln(
          'frontend: $lockPath does not match the fonts of this Flutter SDK:',
        )
        ..writeln(problems.map((problem) => '  $problem').join('\n'))
        ..writeln(
          'Run: dart run tool/fallback_fonts.dart <flutter sdk> --lock',
        );
      exitCode = 1;
      return;
    }

    final mismatched = <String>[];
    await _each(lock.keys, (path) async {
      final file = File('$fontsDirectory/$path');
      if (file.existsSync() &&
          sha256.convert(file.readAsBytesSync()).toString() == lock[path]) {
        return;
      }
      final bytes = await _fetch(client, path);
      if (sha256.convert(bytes).toString() != lock[path]) {
        mismatched.add(path);
        return;
      }
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes);
    });
    if (mismatched.isNotEmpty) {
      stderr
        ..writeln('frontend: downloaded fonts do not match $lockPath:')
        ..writeln(mismatched.map((path) => '  $path').join('\n'));
      exitCode = 1;
      return;
    }
    // A font the lock no longer names must not ship.
    final directory = Directory(fontsDirectory);
    if (!directory.existsSync()) return;
    for (final entity in directory.listSync(recursive: true)) {
      if (entity is! File) continue;
      final path = entity.path
          .replaceAll(r'\', '/')
          .substring(fontsDirectory.length + 1);
      if (!lock.containsKey(path)) entity.deleteSync();
    }
  } finally {
    client.close();
  }
}

/// The font files the engine can ask for, as paths below its base URL, from the source
/// of its list.
Set<String> fontPaths(String engineSource) => {
  for (final match in RegExp(
    r"'([a-z0-9]+/v[0-9]+/[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.woff2)'",
  ).allMatches(engineSource))
    ?match.group(1),
};

/// The lock file: one `<sha256>  <path>` per line, as `shasum` writes and checks.
Map<String, String> parseLock(String lock) {
  final entries = <String, String>{};
  for (final line in lock.split('\n')) {
    if (line.trim().isEmpty || line.startsWith('#')) continue;
    if (line.split('  ') case [final hash, final path]) {
      entries[path.trim()] = hash.trim();
    } else {
      throw FormatException('not a lock line: $line');
    }
  }
  return entries;
}

String formatLock(Map<String, String> lock) {
  final paths = lock.keys.toList()..sort();
  return [
    '# Fonts the web engine of the pinned Flutter SDK falls back to, by SHA-256.',
    '# Written by `make -C frontend fonts-lock`. Never edit by hand.',
    for (final path in paths) '${lock[path]}  $path',
    '',
  ].join('\n');
}

/// What separates the fonts the SDK [wanted] from the ones [locked], in words.
List<String> listDifference(Set<String> wanted, Set<String> locked) => [
  for (final path in wanted.difference(locked).toList()..sort())
    'not in the lock file: $path',
  for (final path in locked.difference(wanted).toList()..sort())
    'no longer used by the SDK: $path',
];

Future<List<int>> _fetch(http.Client client, String path) async {
  final response = await client
      .get(_source.resolve(path))
      .timeout(const Duration(seconds: 60));
  if (response.statusCode != 200) {
    throw HttpException('${response.statusCode} for $path');
  }
  return response.bodyBytes;
}

/// Runs [work] for every item, a few at a time.
Future<void> _each(
  Iterable<String> items,
  Future<void> Function(String) work,
) async {
  final queue = items.toList();
  Future<void> worker() async {
    while (queue.isNotEmpty) {
      await work(queue.removeLast());
    }
  }

  await Future.wait([for (var i = 0; i < 16; i++) worker()]);
}
