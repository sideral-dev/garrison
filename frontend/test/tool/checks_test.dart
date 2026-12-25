import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../../tool/check_coverage.dart';
import '../../tool/check_l10n.dart';
import '../../tool/check_pins.dart';
import '../../tool/deps_age.dart';
import '../../tool/fallback_fonts.dart';
import '../../tool/lint_metrics.dart';
import '../../tool/pseudo_l10n.dart';
import '../../tool/web_csp.dart';
import '../../tool/web_gzip.dart';

void main() {
  group('pins', () {
    test('exact versions and SDK packages pass', () {
      expect(
        unpinned('''
dependencies:
  flutter:
    sdk: flutter
  http: 1.7.0
  intl: 0.20.3
dev_dependencies:
  path: 1.9.1+2
  early: 2.0.0-beta.1
'''),
        isEmpty,
      );
    });

    test('ranges, any, git and path dependencies are reported', () {
      expect(
        unpinned('''
dependencies:
  caret: ^1.2.3
  range: ">=1.0.0 <2.0.0"
  anything: any
  empty:
  from_git:
    git: https://example.invalid/repo.git
  local:
    path: ../local
dev_dependencies:
  partial: 1.2
dependency_overrides:
  http: 1.0.0
'''),
        [
          'dependencies: caret: ^1.2.3',
          'dependencies: range: >=1.0.0 <2.0.0',
          'dependencies: anything: any',
          'dependencies: empty: any',
          startsWith('dependencies: from_git:'),
          startsWith('dependencies: local:'),
          'dev_dependencies: partial: 1.2',
          'dependency_overrides is not allowed',
        ],
      );
    });
  });

  test('pinning removes the caret that `pub add` writes', () {
    expect(
      pinned('''
dependencies:
  flutter:
    sdk: flutter
  http: ^1.7.0
  quoted: "^2.0.0-beta.1"
  exact: 3.0.0
'''),
      '''
dependencies:
  flutter:
    sdk: flutter
  http: 1.7.0
  quoted: 2.0.0-beta.1
  exact: 3.0.0
''',
    );
  });

  group('translations', () {
    String arb(Map<String, Object?> messages) => jsonEncode(messages);
    final english = arb({
      '@@locale': 'en',
      'hello': 'Hello, {name}',
      '@hello': {'description': 'Greeting.'},
      'bye': 'Goodbye',
    });

    test('a complete translation passes', () {
      expect(
        translationProblems({
          'app_en.arb': english,
          'app_pt.arb': arb({'hello': 'Olá, {name}', 'bye': 'Adeus'}),
        }, template: 'app_en.arb'),
        isEmpty,
      );
    });

    test('missing, unknown and mismatched keys are reported', () {
      expect(
        translationProblems({
          'app_en.arb': english,
          'app_pt.arb': arb({'hello': 'Olá, {nome}', 'extra': 'A mais'}),
        }, template: 'app_en.arb'),
        [
          'app_pt.arb: `hello` has other placeholders than app_en.arb',
          'app_pt.arb: `bye` is not translated',
          'app_pt.arb: `extra` is not in app_en.arb',
        ],
      );
    });

    test('a key no code reads is reported', () {
      expect(
        unusedKeys(english, ['Text(l10n.hello(name))', 'final goodbye = 1;']),
        ['app_en.arb: `bye` is not used by any code'],
      );
    });
  });

  group('pseudo-language', () {
    test('text is accented, bracketed and padded by 30%', () {
      expect(pseudoText('Sign in'), '[Sígñ íñ~~~]');
      expect(pseudoText('or'), '[ör~]');
    });

    test('placeholders are left alone', () {
      expect(pseudoText('Hello, {name}'), '[Héllö, {name}~~~~]');
      expect(
        pseudoText('{count, plural, one{1 item} other{{count} items}}'),
        startsWith('[{count, plural, one{1 item} other{{count} items}}'),
      );
    });

    test('the file has every message and no metadata', () {
      final pseudo = jsonDecode(
        pseudoArb(
          jsonEncode({
            '@@locale': 'en',
            'bye': 'Goodbye',
            '@bye': {'description': 'Farewell.'},
          }),
        ),
      ) as Map<String, Object?>;
      expect(pseudo, {'@@locale': 'en_XA', 'bye': '[Göödbýé~~~]'});
    });
  });

  group('coverage', () {
    const lcov = '''
SF:lib/a.dart
DA:1,1
DA:2,0
DA:3,4
end_of_record
SF:lib/data/services/api/api_models.g.dart
DA:1,0
DA:2,0
end_of_record
SF:lib/l10n/app_localizations_en.dart
DA:1,0
end_of_record
SF:lib/b.dart
DA:1,0
end_of_record
''';

    test('generated files are not counted', () {
      final report = Coverage.parse(lcov);
      expect(report.files.keys, ['lib/a.dart', 'lib/b.dart']);
      expect(report.found, 4);
      expect(report.hit, 2);
      expect(report.percent, 50);
      expect(report.files['lib/a.dart']?.missed, 1);
    });

    test('a file no test loads is reported, whatever the percentage', () {
      final report = Coverage.parse(lcov);
      expect(
        unloadedFiles(report, {
          'lib/b.dart': '',
          'lib/a.dart': "import 'package:garrison/constants.dart';",
          // Nothing to execute, so the report cannot list it; a loaded file
          // imports it.
          'lib/constants.dart': '',
          'lib/never_imported.dart': '',
          // Imported only by a file that is not loaded itself.
          'lib/ui/also_missing.dart':
              "import 'package:garrison/never_imported.dart';",
          // Generated, the entry point and browser-only files are not expected.
          'lib/data/services/api/api_models.g.dart': '',
          'lib/l10n/app_localizations_pt.dart': '',
          'lib/main.dart': '',
          'lib/data/services/platform/web_page_web.dart': '',
        }),
        ['lib/never_imported.dart', 'lib/ui/also_missing.dart'],
      );
    });

    test('an empty report is 0%, never a pass by accident', () {
      expect(Coverage.parse('').percent, 0);
    });
  });

  group('content security policy', () {
    final policy = contentSecurityPolicy();

    test('only the origin the app was loaded from is allowed', () {
      expect(policy, contains("default-src 'self'"));
      expect(policy.split('; '), contains("connect-src 'self'"));
      expect(policy, contains("object-src 'none'"));
      expect(policy, contains("base-uri 'self'"));
      // No other origin anywhere, of any scheme.
      expect(policy, isNot(contains('://')));
      expect(policy, isNot(contains('http')));
    });

    test('no inline script, no eval and no wildcard', () {
      final scripts = policy
          .split('; ')
          .firstWhere((directive) => directive.startsWith('script-src'));
      expect(scripts, "script-src 'self' 'wasm-unsafe-eval'");
      expect(policy, isNot(contains('*')));
      expect(policy, isNot(contains("'unsafe-eval'")));
    });

    test('the tag goes first in the head and replaces an earlier one', () {
      const html =
          '<!DOCTYPE html>\n<html>\n<head>\n  <base href="/">\n</head>\n</html>';
      final once = withPolicy(html, 'first');
      final twice = withPolicy(once, 'second');

      expect(
        once,
        contains(
          '<head>\n  <meta http-equiv="Content-Security-Policy" '
          'content="first">\n  <base href="/">',
        ),
      );
      expect(twice, contains('content="second"'));
      expect(twice, isNot(contains('content="first"')));
      expect('Content-Security-Policy'.allMatches(twice), hasLength(1));
    });

    test('a page without a head is refused', () {
      expect(() => withPolicy('<html></html>', 'p'), throwsFormatException);
    });
  });

  group('compressed copies of the web build', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('garrison-web-gzip');
      addTearDown(() => root.deleteSync(recursive: true));
    });

    File write(String path, List<int> bytes) => File('${root.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);

    List<String> gzFiles() => [
      for (final file in root.listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.gz'))
          file.path.substring(root.path.length + 1),
    ]..sort();

    test('code, text and WebAssembly compress; compressed formats do not', () {
      for (final name in [
        'main.dart.0a1b2c3d.js',
        'main.dart.0a1b2c3d.mjs',
        'main.dart.0a1b2c3d.wasm',
        'index.html',
        'assets/AssetManifest.bin.json',
        'assets/AssetManifest.bin',
        'assets/fonts/Roboto-Regular.ttf',
        'assets/shaders/ink_sparkle.frag',
        'canvaskit/skwasm.js.symbols',
        'flutter_bootstrap.JS',
        // The licence texts: a megabyte of text under a name without an extension.
        'assets/NOTICES',
        'assets/NOTICES.65a06263',
      ]) {
        expect(isCompressible(name), isTrue, reason: name);
      }
      for (final name in [
        'fallback-fonts/notosansjp/v56/-F6j.1.woff2',
        'favicon.png',
        'icons/Icon-192.png',
        'main.dart.js.gz',
        'photo.jpeg',
        'LICENSE',
        'assets/NOTICES.png',
        'assets/data.65a06263',
        '.last_build_id',
        'js',
      ]) {
        expect(isCompressible(name), isFalse, reason: name);
      }
    });

    test('each file worth it gets a .gz that unpacks to the same bytes', () {
      final script = utf8.encode('console.log("garrison");\n' * 200);
      write('main.dart.0a1b2c3d.js', script);
      write('assets/fonts/MaterialIcons-Regular.otf', List.filled(4096, 7));
      // Already compressed, by its kind.
      write('fallback-fonts/noto.woff2', List.filled(4096, 7));
      // Too small to get smaller.
      write('version.json', utf8.encode('{}'));

      final written = gzipTree(root);

      expect(gzFiles(), [
        'assets/fonts/MaterialIcons-Regular.otf.gz',
        'main.dart.0a1b2c3d.js.gz',
      ]);
      expect(written, hasLength(2));
      final packed = File('${root.path}/main.dart.0a1b2c3d.js.gz')
          .readAsBytesSync();
      expect(packed.length, lessThan(script.length));
      expect(gzip.decode(packed), script);
      // The files themselves are as they were.
      expect(
        File('${root.path}/main.dart.0a1b2c3d.js').readAsBytesSync(),
        script,
      );
    });

    test('a second run writes the same, and drops what has no file any '
        'more', () {
      write('index.html', utf8.encode('<html>${'garrison ' * 100}</html>'));
      final old = write('main.dart.old.js', utf8.encode('old();' * 100));
      expect(gzipTree(root), hasLength(2));
      final first = File('${root.path}/index.html.gz').readAsBytesSync();

      old.deleteSync();
      // A compressed copy is never compressed again.
      expect(gzipTree(root), hasLength(1));

      expect(gzFiles(), ['index.html.gz']);
      expect(File('${root.path}/index.html.gz').readAsBytesSync(), first);
    });
  });

  group('fallback fonts', () {
    const engineSource = '''
List<NotoFont> getFallbackFontList() => <NotoFont>[
  NotoFont(
    'Noto Color Emoji 0',
    'notocoloremoji/v39/Yq6P-KqIXTD0t4D9z1ESnKM3-HpFabsE4tq3luCC7p-aXxcn.0.woff2',
    index: 0,
  ),
  NotoFont('Noto Sans JP 1', 'notosansjp/v56/-F6j_fjtq.1.woff2', index: 1),
  NotoFont('Noto Sans JP 1 again', 'notosansjp/v56/-F6j_fjtq.1.woff2', index: 2),
];
''';

    test('the font files are read from the engine source, each once', () {
      expect(fontPaths(engineSource), {
        'notocoloremoji/v39/Yq6P-KqIXTD0t4D9z1ESnKM3-HpFabsE4tq3luCC7p-aXxcn.0.woff2',
        'notosansjp/v56/-F6j_fjtq.1.woff2',
      });
    });

    test('the lock file is sorted and reads back as written', () {
      final lock = {'b/v1/x.woff2': 'bbb', 'a/v2/y.woff2': 'aaa'};
      final text = formatLock(lock);
      expect(text.split('\n').where((line) => !line.startsWith('#')).toList(), [
        'aaa  a/v2/y.woff2',
        'bbb  b/v1/x.woff2',
        '',
      ]);
      expect(parseLock(text), lock);
      expect(() => parseLock('no-hash-here'), throwsFormatException);
    });

    test('a font list that changed with the SDK is spelled out', () {
      expect(listDifference({'a', 'b'}, {'a', 'b'}), isEmpty);
      expect(listDifference({'a', 'new'}, {'a', 'old'}), [
        'not in the lock file: new',
        'no longer used by the SDK: old',
      ]);
    });

    test('the committed lock file matches the pinned SDK', () {
      final engine = File(
        '../.bin/flutter-sdk/engine/src/flutter/lib/web_ui/lib/src/engine/'
        'font_fallback_data.dart',
      );
      final lock = parseLock(File(lockPath).readAsStringSync());
      expect(
        listDifference(fontPaths(engine.readAsStringSync()), lock.keys.toSet()),
        isEmpty,
        reason: 'run `make -C frontend fonts-lock`',
      );
      expect(lock.values, everyElement(matches(RegExp(r'^[0-9a-f]{64}$'))));
    });

    test('the app is told to get them from its own origin', () {
      expect(
        File('web/flutter_bootstrap.js').readAsStringSync(),
        contains('fontFallbackBaseUrl: "fallback-fonts/"'),
      );
    });
  });

  group('web bootstrap', () {
    test('enables WebAssembly for Chromium, Safari and Firefox', () {
      final bootstrap = File('web/flutter_bootstrap.js').readAsStringSync();
      final match = RegExp(r'wasmAllowList\s*:\s*\{([^}]*)\}')
          .firstMatch(bootstrap);
      expect(match, isNotNull);
      final allowList = match?.group(1) ?? '';
      for (final engine in ['blink', 'webkit', 'gecko']) {
        expect(
          allowList,
          matches(RegExp('\\b$engine\\s*:\\s*true\\b')),
          reason: '$engine must be enabled in wasmAllowList',
        );
      }
    });
  });

  group('the Android build', () {
    test('checks the Gradle distribution it downloads', () {
      expect(
        File('android/gradle/wrapper/gradle-wrapper.properties')
            .readAsStringSync(),
        matches(
          RegExp(r'^distributionSha256Sum=[0-9a-f]{64}$', multiLine: true),
        ),
      );
    });

    // Gradle verifies nothing, without a word, when this file is missing.
    test('checks every artifact Gradle downloads', () {
      final metadata = File('android/gradle/verification-metadata.xml')
          .readAsStringSync();
      expect(metadata, contains('<verify-metadata>true</verify-metadata>'));
      expect(metadata, isNot(contains('trusted-artifacts')));
      expect(
        RegExp('<sha256 value="[0-9a-f]{64}"').allMatches(metadata).length,
        greaterThan(1000),
      );
      // The build tool of the other operating systems, which CI runs on.
      expect(metadata, contains('-linux.jar'));
    });
  });

  group('single sign-on in the platform projects', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();

    /// The `<activity ...>...</activity>` elements of the manifest.
    final activities = RegExp(
      r'<activity\b.*?</activity>',
      dotAll: true,
    ).allMatches(manifest).map((match) => match[0] ?? '').toList();

    test('Android: the answer of a Custom Tab reaches the package\'s callback '
        'activity, by the app\'s own scheme and no other', () {
      final callback = activities.singleWhere(
        (activity) => activity.contains(
          'android:name="com.linusu.flutter_web_auth_2.CallbackActivity"',
        ),
      );
      // A browser starts it, so it is exported; it lives in no task of its own.
      expect(callback, contains('android:exported="true"'));
      expect(callback, contains('android:taskAffinity=""'));
      expect(
        RegExp('<data [^>]*>').allMatches(callback).map((data) => data[0]),
        [r'<data android:scheme="${authCallbackScheme}"/>'],
      );
      expect(
        RegExp('<action [^>]*>')
            .allMatches(callback)
            .map((action) => action[0]),
        ['<action android:name="android.intent.action.VIEW"/>'],
      );
    });

    test('Android: no other activity takes a link, and Flutter turns none into '
        'a route', () {
      // Every scheme the app claims, anywhere in the manifest.
      expect(
        RegExp(r'<data [^>]*android:scheme="([^"]+)"')
            .allMatches(manifest)
            .map((data) => data[1]),
        unorderedEquals([
          // The callback of single sign-on, wired from Gradle manifestPlaceholders.
          r'${authCallbackScheme}',
          // A question to the system (`<queries>`), not a claim: who opens a page.
          'https',
        ]),
      );
      final main = activities.singleWhere(
        (activity) => activity.contains('android:name=".MainActivity"'),
      );
      expect(main, isNot(contains('android.intent.category.BROWSABLE')));
      expect(main, isNot(contains('android.intent.action.VIEW')));
      expect(
        main,
        contains(
          '<meta-data android:name="flutter_deeplinking_enabled" '
          'android:value="false"/>',
        ),
      );
      // Two activities, and only the callback and the launcher are exported.
      expect(activities, hasLength(2));
    });

    test('Android: cleartext traffic and backups stay off in release, and '
        'data extraction rules exclude every domain', () {
      expect(manifest, contains('android:allowBackup="false"'));
      expect(manifest, contains('android:fullBackupContent="false"'));
      expect(manifest, contains('android:usesCleartextTraffic="false"'));

      final debugManifest = File('android/app/src/debug/AndroidManifest.xml')
          .readAsStringSync();
      expect(debugManifest, contains('android:usesCleartextTraffic="true"'));
      expect(
        debugManifest,
        contains('tools:replace="android:usesCleartextTraffic"'),
      );

      final rules = File(
        'android/app/src/main/res/xml/data_extraction_rules.xml',
      ).readAsStringSync();
      final excludes = RegExp(r'<exclude\b[^>]*>').allMatches(rules).toList();
      expect(excludes, isNotEmpty);
      for (final exclude in excludes) {
        expect(exclude.group(0), contains('path="."'));
      }
    });

    for (final plist in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      test('$plist claims no link: the browser session answers the app that '
          'opened it', () {
        final content = File(plist).readAsStringSync();

        expect(content, isNot(contains('CFBundleURLTypes')));
        expect(content, isNot(contains('CFBundleURLSchemes')));
      });
    }

    test('iOS: Flutter turns no link into a route', () {
      expect(
        File('ios/Runner/Info.plist').readAsStringSync(),
        matches(RegExp(r'<key>FlutterDeepLinkingEnabled</key>\s*<false/>')),
      );
    });

    test(
      'the scheme the app used to have is nowhere in a platform project',
      () {
        final leftovers = [
          for (final folder in [
            'android/app/src',
            'ios/Runner',
            'macos/Runner',
          ])
            for (final file in Directory(
              folder,
            ).listSync(recursive: true).whereType<File>())
              if (file.path.endsWith('.xml') ||
                  file.path.endsWith('.plist') ||
                  file.path.endsWith('.entitlements'))
                // As a scheme of a link, in a manifest or in a property list.
                if (RegExp(
                  'garrison://|scheme="garrison"|<string>garrison</string>\\s*</array>',
                ).hasMatch(file.readAsStringSync()))
                  file.path,
        ];
        expect(leftovers, isEmpty);
      },
    );

    test(
      'platform projects keep app ID configurable and use neutral metadata',
      () {
        final gradle = File('android/app/build.gradle.kts').readAsStringSync();
        expect(gradle, contains('namespace = "garrison.app"'));
        expect(gradle, contains('GARRISON_APP_ID'));
        expect(gradle, contains('GARRISON_AUTH_CALLBACK_SCHEME'));
        expect(gradle, contains('manifestPlaceholders["authCallbackScheme"]'));
        expect(
          File('android/app/src/main/kotlin/garrison/app/MainActivity.kt')
              .existsSync(),
          isTrue,
        );

        for (final path in [
          'ios/Runner/AppId.xcconfig',
          'macos/Runner/Configs/AppId.xcconfig',
        ]) {
          final content = File(path).readAsStringSync();
          expect(content, contains('GARRISON_APP_ID = dev.sideral.garrison'));
          expect(content, contains('#include? "AppId.local.xcconfig"'));
        }
        expect(
          File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync(),
          isNot(contains('dev.sideral.garrison')),
        );
        expect(
          File('macos/Runner.xcodeproj/project.pbxproj').readAsStringSync(),
          isNot(contains('dev.sideral.garrison')),
        );
        expect(
          File('macos/Runner/Configs/AppInfo.xcconfig').readAsStringSync(),
          contains(r'PRODUCT_BUNDLE_IDENTIFIER = $(GARRISON_APP_ID)'),
        );
        expect(
          File('macos/Runner/Configs/AppInfo.xcconfig').readAsStringSync(),
          isNot(contains('dev.sideral')),
        );
        expect(
          File('linux/CMakeLists.txt').readAsStringSync(),
          contains('ENV{GARRISON_APP_ID}'),
        );
        expect(
          File('windows/runner/Runner.rc').readAsStringSync(),
          isNot(contains('dev.sideral')),
        );
      },
    );

    test('Android release builds require a release keystore or explicit debug opt-in', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, contains('GARRISON_ALLOW_DEBUG_SIGNING'));
      expect(gradle, contains('gradle.taskGraph.whenReady'));
      expect(gradle, contains('GradleException'));

      final releaseWorkflow = File('../.github/workflows/release.yml')
          .readAsStringSync();
      expect(releaseWorkflow, contains('GARRISON_ALLOW_DEBUG_SIGNING=true'));
      expect(
        releaseWorkflow,
        contains('GARRISON_ANDROID_KEYSTORE_BASE64 is required'),
      );
    });
  });

  group('the second linter', () {
    test('its client refuses every request', () async {
      await expectLater(
        NoNetworkClient().get(Uri.https('pub.dev', '/api/packages/x')),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('the Makefile runs it only through the wrapper', () {
      final makefile = File('Makefile').readAsStringSync();
      expect(makefile, contains('tool/lint_metrics.dart'));
      expect(makefile, isNot(contains('dart_code_linter:metrics')));
    });
  });

  group('release age', () {
    test('only packages from pub.dev are checked', () {
      expect(
        hostedPackages('''
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      url: "https://pub.dev"
    source: hosted
    version: "1.7.0"
  flutter:
    dependency: "direct main"
    description: flutter
    source: sdk
    version: "0.0.0"
'''),
        {'http': '1.7.0'},
      );
    });

    test('a version is too young until the days have passed', () {
      final published = publishedAt('{"published":"2026-12-10T12:00:00.000Z"}');
      expect(
        isTooYoung(published, DateTime.utc(2026, 12, 17, 11, 59), days: 7),
        isTrue,
      );
      expect(
        isTooYoung(published, DateTime.utc(2026, 12, 17, 12), days: 7),
        isFalse,
      );
    });

    test('the publisher is read from what pub.dev answers', () {
      expect(publisherOf('{"publisherId":"flutter.dev"}'), 'flutter.dev');
      expect(publisherOf('{"publisherId":null}'), isNull);
      expect(() => publisherOf('{}'), throwsFormatException);
      expect(() => publisherOf('{"publisherId":42}'), throwsFormatException);
      expect(() => publisherOf('not json'), throwsFormatException);
    });

    test(
      'malformed JSON in renovate, pseudo ARB, and ARB messages fails cleanly',
      () {
        expect(() => noWaitPackages('[]'), throwsFormatException);
        expect(() => pseudoArb('[]'), throwsFormatException);
        expect(
          () =>
              translationProblems({'app_en.arb': '[]'}, template: 'app_en.arb'),
          throwsFormatException,
        );
        expect(
          () => translationProblems({
            'app_en.arb': '{"hello": 123}',
          }, template: 'app_en.arb'),
          throwsFormatException,
        );
      },
    );

    test('only the language teams and Google skip the waiting period', () {
      expect(teamPublishers, {
        'dart.dev',
        'tools.dart.dev',
        'flutter.dev',
        'google.dev',
      });
    });

    test('direct dependencies are the ones pinned by version', () {
      expect(
        directPackages('''
dependencies:
  flutter:
    sdk: flutter
  http: 1.7.0
dev_dependencies:
  flutter_test:
    sdk: flutter
  yaml: 3.1.4
'''),
        {'http', 'yaml'},
      );
    });

    test(
      'the packages Renovate does not hold back are read from its config',
      () {
        expect(
          noWaitPackages('''
{"packageRules": [
  {"matchDatasources": ["dart"], "matchPackageNames": ["http", "web"], "minimumReleaseAge": "0 days"},
  {"matchDatasources": ["go"], "matchPackageNames": ["golang.org/x/**"], "minimumReleaseAge": "0 days"},
  {"matchDatasources": ["dart"], "matchPackageNames": ["skills"], "prBodyNotes": ["x"]}
]}'''),
          {'http', 'web'},
        );
        expect(noWaitPackages('{}'), isEmpty);
      },
    );
  });
}
