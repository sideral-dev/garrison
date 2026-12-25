// Fails when a locked package version was published less than 7 days ago.
//
//   dart run tool/deps_age.dart [days]
//
// A new release gets a week for problems to surface before the repo takes it. Packages
// published by the Dart, Flutter and Google teams (`teamPublishers`) do not wait: their
// releases go through a release process of their own.
//
// Renovate follows the same rule but cannot see who published a package, so
// `renovate.json` names the app's direct dependencies that do not wait. This check also
// fails when that list and pub.dev disagree.
//
// It asks pub.dev, so it is not part of `check-fast`.
import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// The pub.dev publishers whose packages are taken without a waiting period.
const teamPublishers = {
  'dart.dev',
  'tools.dart.dev',
  'flutter.dev',
  'google.dev',
};

Future<void> main(List<String> arguments) async {
  final days = arguments.isEmpty ? 7 : int.parse(arguments.first);
  final locked = hostedPackages(File('pubspec.lock').readAsStringSync());
  final direct = directPackages(File('pubspec.yaml').readAsStringSync())
      .where(locked.containsKey);
  final listed = noWaitPackages(File('../renovate.json').readAsStringSync());
  final pub = _PubDev();
  final tooYoung = <String>[];
  final fromTeams = <String>{};
  var exempt = 0;
  try {
    for (final MapEntry(key: name, value: version) in locked.entries) {
      final published = publishedAt(
        await pub.get('/api/packages/$name/versions/$version'),
      );
      if (!isTooYoung(published, DateTime.now(), days: days)) continue;
      if (teamPublishers.contains(await pub.publisher(name))) {
        exempt++;
      } else {
        final date = published.toIso8601String().substring(0, 10);
        tooYoung.add('$name $version (published $date)');
      }
    }
    for (final name in direct) {
      if (teamPublishers.contains(await pub.publisher(name))) {
        fromTeams.add(name);
      }
    }
  } on IOException catch (error) {
    stderr.writeln('frontend: pub.dev could not be asked: $error');
    exitCode = 1;
    return;
  } on FormatException catch (error) {
    stderr.writeln('frontend: pub.dev returned invalid JSON: $error');
    exitCode = 1;
    return;
  } finally {
    pub.close();
  }

  if (tooYoung.isNotEmpty) {
    stderr.writeln('frontend: locked versions younger than $days days:');
    for (final package in tooYoung) {
      stderr.writeln('  $package');
    }
    stderr.writeln(
      'Pin the previous version, or wait. Only packages published by '
      '${teamPublishers.join(', ')} are taken at once.',
    );
    exitCode = 1;
  }
  if (!_sameNames(listed, fromTeams)) {
    stderr.writeln(
      'frontend: the pub packages without a waiting period in renovate.json '
      'must be the direct dependencies published by '
      '${teamPublishers.join(', ')}:',
    );
    for (final name in fromTeams.toList()..sort()) {
      stderr.writeln('  "$name",');
    }
    exitCode = 1;
  }
  if (exitCode == 0) {
    stdout.writeln(
      '${locked.length} locked packages are at least $days days old, or come '
      'from the Dart, Flutter and Google teams ($exempt)',
    );
  }
}

/// The packages of [lockfile] that come from pub.dev, with their locked versions.
Map<String, String> hostedPackages(String lockfile) {
  final packages = (loadYaml(lockfile) as YamlMap)['packages'] as YamlMap;
  return {
    for (final MapEntry(key: name as String, value: package as YamlMap)
        in packages.entries)
      if (package['source'] == 'hosted') name: package['version'] as String,
  };
}

/// The packages [pubspec] depends on by version: not the ones that come with the SDK.
Set<String> directPackages(String pubspec) {
  final document = loadYaml(pubspec) as YamlMap;
  return {
    for (final section in ['dependencies', 'dev_dependencies'])
      if (document[section] case final YamlMap packages)
        for (final MapEntry(key: name as String, :value) in packages.entries)
          if (value is String) name,
  };
}

/// The pub packages [renovate] (the content of `renovate.json`) updates without a
/// waiting period.
Set<String> noWaitPackages(String renovate) {
  final config = switch (jsonDecode(renovate)) {
    final Map<String, Object?> map => map,
    _ => throw const FormatException('renovate.json must be a JSON object'),
  };
  final rules = switch (config['packageRules']) {
    final List<Object?> list => list.whereType<Map<String, Object?>>(),
    _ => const <Map<String, Object?>>[],
  };
  return {
    for (final rule in rules)
      if (rule case {
        'matchDatasources': ['dart'],
        'minimumReleaseAge': '0 days',
        'matchPackageNames': final List<Object?> names,
      })
        ...names.whereType<String>(),
  };
}

/// When the version described by pub.dev's JSON [body] was published.
DateTime publishedAt(String body) => switch (jsonDecode(body)) {
  {'published': final String published} => DateTime.parse(published),
  _ => throw const FormatException('pub.dev response lacks published'),
};

/// The verified publisher in pub.dev's JSON [body], or null when the package has none.
String? publisherOf(String body) => switch (jsonDecode(body)) {
  {'publisherId': final String? id} => id,
  _ => throw const FormatException('pub.dev response lacks publisherId'),
};

bool isTooYoung(DateTime published, DateTime now, {required int days}) =>
    now.difference(published) < Duration(days: days);

bool _sameNames(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

final class _PubDev {
  final _client = HttpClient();
  final _publishers = <String, String?>{};

  /// Returns the body pub.dev answers for [path].
  ///
  /// Throws an [HttpException] on any status other than 200.
  Future<String> get(String path) async {
    final request = await _client.getUrl(Uri.https('pub.dev', path));
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    if (response.statusCode != 200) {
      throw HttpException('status ${response.statusCode} for $path');
    }
    return body;
  }

  Future<String?> publisher(String name) async {
    if (_publishers.containsKey(name)) return _publishers[name];
    return _publishers[name] = publisherOf(
      await get('/api/packages/$name/publisher'),
    );
  }

  void close() => _client.close();
}
