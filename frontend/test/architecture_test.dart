import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _apiError = 'data/services/api/api_error.dart';

/// The layering rules of `lib/`, checked on the import statements.
///
/// Each layer lists what it may import from this package. The composition root
/// (`main.dart`, `app.dart`, `config/dependencies.dart`, `routing/`) wires the layers
/// together and may import all of them.
final List<({String layer, List<String> mayImport})> _rules = [
  (layer: 'utils/', mayImport: ['utils/']),
  (layer: 'config/app_config.dart', mayImport: ['utils/']),
  (layer: 'domain/', mayImport: ['domain/', 'utils/']),
  (layer: 'data/services/', mayImport: ['data/services/', 'domain/', 'utils/']),
  (
    layer: 'data/repositories/',
    mayImport: ['data/repositories/', 'data/services/', 'domain/', 'utils/'],
  ),
  (
    layer: 'ui/core/',
    // The API error is the app's error vocabulary: the UI translates its code.
    mayImport: ['ui/core/', 'domain/', 'utils/', 'l10n/', _apiError],
  ),
  (
    layer: 'ui/features/',
    mayImport: [
      'ui/core/',
      'data/repositories/',
      'domain/',
      'utils/',
      'l10n/',
      'routing/routes.dart',
      _apiError,
    ],
  ),
];

const _compositionRoot = [
  'main.dart',
  'app.dart',
  'config/dependencies.dart',
  'routing/',
];

/// Third-party packages that only one place may touch, so each can be replaced there.
const _confined = {
  'package:flutter_secure_storage/': ['data/services/token_store.dart'],
  'package:shared_preferences/': ['data/services/preferences_store.dart'],
  'package:url_launcher/': ['data/services/platform/system_browser.dart'],
  // The browser session of Android, iOS and macOS. Its desktop side would open a
  // web view inside the app: nothing else may reach it.
  'package:flutter_web_auth_2': ['data/services/browser_session_sign_on.dart'],
  'package:desktop_webview_window/': <String>[],
  'package:window_to_front/': <String>[],
  'package:web/': ['data/services/platform/web_page_web.dart'],
  'package:http/': ['data/services/', 'config/dependencies.dart'],
  'package:crypto/': ['data/services/pkce.dart'],
  'package:sentry/': ['data/services/telemetry/sentry_crash_reports.dart'],
  'package:meta/': ['data/', 'domain/'],
  'package:provider/': ['config/dependencies.dart', 'app.dart', 'main.dart'],
  'package:go_router/': ['routing/', 'app.dart'],
};

final _import = RegExp(
  r"""^(?:import|export)\s+'([^']+)'|^\s+if \(dart\.library\.\w+\)\s+'([^']+)'""",
  multiLine: true,
);

/// Every Dart file of lib/, by its path below lib/, except what tools generate.
Map<String, String> _sources() => {
  for (final file in Directory(
    'lib',
  ).listSync(recursive: true).whereType<File>())
    if (file.path.endsWith('.dart') &&
        !file.path.endsWith('.g.dart') &&
        !file.path.contains('lib/l10n/'))
      file.path.substring('lib/'.length): file.readAsStringSync(),
};

Iterable<String> _imports(String source) => _import
    .allMatches(source)
    .map((match) => match.group(1) ?? match.group(2) ?? '');

void main() {
  final sources = _sources();

  test('there are sources to check', () {
    expect(sources.length, greaterThan(30));
    expect(sources, contains('ui/features/auth/views/sign_in_screen.dart'));
  });

  test('each layer imports only the layers below it', () {
    final problems = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      if (_compositionRoot.any(path.startsWith)) continue;
      final rule = _rules
          .where((rule) => path.startsWith(rule.layer))
          .firstOrNull;
      if (rule == null) {
        problems.add(
          '$path is in no layer: add it to test/architecture_test.dart',
        );
        continue;
      }
      for (final import in _imports(source)) {
        if (!import.startsWith('package:garrison/')) continue;
        final target = import.substring('package:garrison/'.length);
        // Its own feature, and the layers its rule names.
        final ownFeature = RegExp(r'^ui/features/\w+/').stringMatch(path);
        if (ownFeature != null && target.startsWith(ownFeature)) continue;
        if (!rule.mayImport.any(target.startsWith)) {
          problems.add('$path imports $target');
        }
      }
    }
    expect(problems, isEmpty);
  });

  test('a feature never imports another feature', () {
    final problems = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      final feature = RegExp(r'^ui/features/(\w+)/').firstMatch(path)?.group(1);
      if (feature == null) continue;
      for (final import in _imports(source)) {
        final other = RegExp(r'^package:garrison/ui/features/(\w+)/')
            .firstMatch(import)
            ?.group(1);
        if (other != null && other != feature) {
          problems.add('$path imports the $other feature');
        }
      }
    }
    expect(problems, isEmpty);
  });

  test('imports of this package are package imports', () {
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        for (final import in _imports(source))
          if (!import.contains(':')) '$path imports $import',
    ];
    expect(problems, isEmpty);
  });

  test('each third-party package is used in one place', () {
    final problems = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      for (final import in _imports(source)) {
        for (final MapEntry(key: package, value: allowed)
            in _confined.entries) {
          if (import.startsWith(package) && !allowed.any(path.startsWith)) {
            problems.add('$path imports $import');
          }
        }
      }
    }
    expect(problems, isEmpty);
  });

  test('browser-only libraries stay in files that end in _web.dart', () {
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (!path.endsWith('_web.dart'))
          for (final import in _imports(source))
            if (import.startsWith('dart:js') ||
                import.startsWith('dart:html') ||
                import.startsWith('package:web/') ||
                import.endsWith('/browser_client.dart'))
              '$path imports $import',
    ];
    expect(problems, isEmpty);
  });

  test('colours are written in the theme only', () {
    final colour = RegExp(r'\bColors\.\w|\bColor\(0x|\bColor\.from');
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (!path.startsWith('ui/core/themes/') && colour.hasMatch(source))
          '$path has a colour value: take it from the theme',
    ];
    expect(problems, isEmpty);
  });

  test('keys are declared in ui/core/keys.dart only', () {
    final key = RegExp(r'\b(?:Value|Object|Unique|Global)?Key(?:<\w+>)?\(');
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (path.startsWith('ui/') &&
            path != 'ui/core/keys.dart' &&
            key.hasMatch(source))
          '$path creates a key: declare it in Keys',
    ];
    expect(problems, isEmpty);
  });

  test('the build environment is read in config/app_config.dart only', () {
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (path != 'config/app_config.dart' &&
            RegExp(r'\b(?:String|bool|int)\.fromEnvironment').hasMatch(source))
          '$path reads the build environment',
    ];
    expect(problems, isEmpty);
  });

  test('the stored server is read and written by its repository only', () {
    // Whoever else kept an address could go on talking to a server after the person
    // chose another one.
    const store = 'package:garrison/data/services/server_store.dart';
    const allowed = [
      'data/repositories/server_repository.dart',
      'config/dependencies.dart',
    ];
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (!allowed.contains(path) && _imports(source).contains(store))
          '$path imports the server store',
    ];
    expect(sources, contains('data/services/server_store.dart'));
    expect(problems, isEmpty);
  });

  test('diagnostics leave through the relay, from the exporter and the crash '
      'reports only', () {
    // Sent any other way a diagnostic would skip the gate, or leave a span of its
    // own and so make spans for ever.
    const senders = [
      'data/services/telemetry/span_exporter.dart',
      'data/services/telemetry/sentry_crash_reports.dart',
    ];
    final relayed = RegExp(r'\.relay\(|ApiOperation\.relay(?:Traces|Errors)\b');
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (!senders.contains(path) && relayed.hasMatch(source))
          '$path sends diagnostics itself',
    ];
    for (final sender in senders) {
      expect(sources[sender], matches(relayed), reason: sender);
    }
    expect(problems, isEmpty);
  });

  test('a function that returns a Result is marked @useResult', () {
    // The analyzer then refuses a call whose result is dropped, awaited or not.
    final declaration = RegExp(
      r'^\s*(?:static\s+)?(?:Future<)?Result<.*>\s+\w+(?:<\w+>)?\(',
    );
    final unmarked = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      final lines = source.split('\n');
      for (final (index, line) in lines.indexed) {
        if (!declaration.hasMatch(line)) continue;
        if (index == 0 || lines[index - 1].trim() != '@useResult') {
          unmarked.add('lib/$path:${index + 1}');
        }
      }
    }
    expect(unmarked, isEmpty);
  });

  test('owned providers in dependencies.dart are disposed (no .value on '
      'ChangeNotifierProvider)', () {
    final deps = sources['config/dependencies.dart'] ?? '';
    expect(
      RegExp(r'ChangeNotifierProvider(?:<[^>]+>)?\.value\b').hasMatch(deps),
      isFalse,
      reason:
          'use create: (with lazy: false when eager) so MultiProvider '
          'disposes owned notifiers',
    );
  });

  test('ChangeNotifiers with async methods guard notifyListeners against '
      'disposal', () {
    final problems = <String>[];
    final asyncMethod = RegExp(r'\basync\s*\{');
    for (final MapEntry(key: path, value: source) in sources.entries) {
      if (!source.contains('extends ChangeNotifier')) continue;
      if (!asyncMethod.hasMatch(source)) continue;
      if (!source.contains('notifyListeners(')) continue;
      if (!source.contains('_disposed')) {
        problems.add(
          '$path has async notifyListeners without a _disposed guard',
        );
      }
    }
    expect(problems, isEmpty);
  });

  test('parameterized domain models are @immutable and override == and hashCode', () {
    // context.select compares states and models with ==; missing equality triggers extra rebuilds.
    final classDecl = RegExp(
      r'final class const (\w+)\(([^)]*)\)(?:\s+(?:extends|implements)\s+[\w,\s]+)?\s*(;|\{)',
    );
    final problems = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      if (!path.startsWith('domain/models/')) continue;
      for (final match in classDecl.allMatches(source)) {
        final name = match.group(1) ?? '';
        final params = (match.group(2) ?? '').trim();
        final isEmptyNonState = params.isEmpty && !path.endsWith('_state.dart');
        if (params.isEmpty && !isEmptyNonState) continue;
        final bodyStart = match.start;
        final nextClass = source.indexOf('final class', match.end);
        final section = nextClass == -1
            ? source.substring(bodyStart)
            : source.substring(bodyStart, nextClass);
        final hasEq = section.contains('operator ==(');
        final hasHash = section.contains('int get hashCode');
        final hasImmutable =
            source.substring(0, bodyStart).trimRight().endsWith('@immutable') ||
            RegExp(r'@immutable\s+sealed class\b').hasMatch(source);
        if (!hasImmutable || match.group(3) == ';' || !hasEq || !hasHash) {
          problems.add(
            '$path ($name) must be @immutable and override operator == and hashCode',
          );
        }
      }
    }
    expect(problems, isEmpty);
  });

  test('every non-SDK dependency in pubspec.yaml is imported in lib/', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final depsSection = RegExp(
      r'^dependencies:\n((?:  .*\n)+)',
      multiLine: true,
    ).firstMatch(pubspec)?.group(1);
    if (depsSection == null) {
      fail('pubspec.yaml has no dependencies section');
    }
    final declared = <String>[];
    final lines = depsSection.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final match = RegExp(r'^  ([a-z0-9_]+):(.*)$').firstMatch(lines[i]);
      if (match == null) continue;
      final pkg = match.group(1) ?? '';
      final value = (match.group(2) ?? '').trim();
      if (value.isEmpty &&
          i + 1 < lines.length &&
          lines[i + 1].contains('sdk:')) {
        continue;
      }
      declared.add(pkg);
    }
    final allLib = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .map((file) => file.readAsStringSync())
        .join('\n');
    final unused = [
      for (final pkg in declared)
        if (!allLib.contains('package:$pkg/')) pkg,
    ];
    expect(unused, isEmpty);
  });

  test(
    'untrusted query parameters are read only through safeQueryParameters',
    () {
      final getter = RegExp(r'\.queryParameters\b');
      final lineComment = RegExp(r'//.*');
      final problems = [
        for (final MapEntry(key: path, value: source) in sources.entries)
          if (getter.hasMatch(source.replaceAll(lineComment, '')))
            '$path reads .queryParameters directly: use safeQueryParameters',
      ];
      expect(sources, contains('utils/safe_uri.dart'));
      expect(problems, isEmpty);
    },
  );

  test('every Stream.listen call in lib/ specifies onError:', () {
    final listenCall = RegExp(r'\.listen\(');
    final lineComment = RegExp(r'//.*');
    final problems = <String>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      final code = source.replaceAll(lineComment, '');
      for (final match in listenCall.allMatches(code)) {
        final start = match.end - 1;
        var depth = 0;
        var end = start;
        for (; end < code.length; end++) {
          final char = code[end];
          if (char == '(') {
            depth++;
          } else if (char == ')') {
            depth--;
            if (depth == 0) break;
          }
        }
        final args = code.substring(start, end);
        if (!args.contains('onError:')) {
          problems.add('$path calls .listen() without an onError: handler');
        }
      }
    }
    expect(problems, isEmpty);
  });

  test('lib/ and tool/ avoid unchecked jsonDecode(...) as casts', () {
    final unchecked = RegExp(r'jsonDecode\([^)]*\)\s*\)*\s+as\b');
    final lineComment = RegExp(r'//.*');
    final toolSources = {
      for (final file in Directory(
        'tool',
      ).listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart')) file.path: file.readAsStringSync(),
    };
    final allSources = {
      for (final entry in sources.entries) 'lib/${entry.key}': entry.value,
      ...toolSources,
    };
    final problems = [
      for (final MapEntry(key: path, value: source) in allSources.entries)
        if (unchecked.hasMatch(source.replaceAll(lineComment, '')))
          '$path casts jsonDecode() with `as`: use pattern matching instead',
    ];
    expect(problems, isEmpty);
  });

  test('dart:io HTTP clients and SecurityContext stay in http_client_io.dart', () {
    // Only createApiHttpClient configures the TLS 1.3 + post-quantum SecurityContext
    // and TransportErrorClient wrapper; nothing else in lib/ may bypass it.
    const allowed = 'data/services/platform/http_client_io.dart';
    final bypass = RegExp(
      r'\b(?:HttpClient|IOClient|SecurityContext|http\.Client)\s*\(',
    );
    final lineComment = RegExp(r'//.*');
    final problems = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (path != allowed &&
            bypass.hasMatch(source.replaceAll(lineComment, '')))
          '$path constructs a raw HTTP client or SecurityContext: use createApiHttpClient',
    ];
    expect(sources, contains(allowed));
    expect(problems, isEmpty);
  });
}
