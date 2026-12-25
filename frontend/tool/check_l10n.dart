// Checks the translations in lib/l10n.
//
//   dart run tool/check_l10n.dart
//
// Fails on: a key missing in a language, a key the English file does not have, a
// translation whose placeholders differ from the English text, and a key no code uses.
// Run `flutter gen-l10n` first: the generated class is where usage is looked up.
import 'dart:convert';
import 'dart:io';

const arbDirectory = 'lib/l10n';
const templateName = 'app_en.arb';

/// Generated from the template by tool/pseudo_l10n.dart; `make generate-check` covers it.
const generatedArbs = {'app_en_XA.arb'};

void main() {
  final arbs = {
    for (final file in Directory(arbDirectory).listSync().whereType<File>())
      if (file.path.endsWith('.arb') &&
          !generatedArbs.contains(file.uri.pathSegments.last))
        file.uri.pathSegments.last: file.readAsStringSync(),
  };
  final sources = [
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.dart') && !file.path.contains('/l10n/'))
        file.readAsStringSync(),
  ];

  final templateContent = arbs[templateName];
  if (templateContent == null) {
    stderr.writeln('frontend: missing template $templateName');
    exitCode = 1;
    return;
  }
  final problems = [
    ...translationProblems(arbs, template: templateName),
    ...unusedKeys(templateContent, sources),
  ];
  if (problems.isEmpty) return;
  stderr.writeln('frontend: translation problems:');
  for (final problem in problems) {
    stderr.writeln('  $problem');
  }
  exitCode = 1;
}

Map<String, String> _messages(String arb) {
  final decoded = switch (jsonDecode(arb)) {
    final Map<String, Object?> map => map,
    _ => throw const FormatException('ARB file must be a JSON object'),
  };
  return {
    for (final MapEntry(:key, :value) in decoded.entries)
      if (!key.startsWith('@'))
        key: switch (value) {
          final String text => text,
          _ => throw FormatException('ARB key "$key" must be a string'),
        },
  };
}

Set<String> _placeholders(String message) => {
  for (final match in RegExp(r'\{(\w+)').allMatches(message)) ?match.group(1),
};

/// Differences between each translation in [arbs] (file name to content) and the
/// [template].
List<String> translationProblems(
  Map<String, String> arbs, {
  required String template,
}) {
  final templateContent = arbs[template];
  if (templateContent == null) {
    return ['$template: missing template file'];
  }
  final source = _messages(templateContent);
  final problems = <String>[];
  for (final MapEntry(key: name, value: content) in arbs.entries) {
    if (name == template) continue;
    final translated = _messages(content);
    for (final MapEntry(:key, value: sourceMessage) in source.entries) {
      final translation = translated[key];
      if (translation == null) {
        problems.add('$name: `$key` is not translated');
      } else if (!_sameSet(
        _placeholders(translation),
        _placeholders(sourceMessage),
      )) {
        problems.add('$name: `$key` has other placeholders than $template');
      }
    }
    for (final key in translated.keys) {
      if (!source.containsKey(key)) {
        problems.add('$name: `$key` is not in $template');
      }
    }
  }
  return problems;
}

/// The keys of the [template] that no file in [sources] reads.
List<String> unusedKeys(String template, List<String> sources) {
  final code = sources.join('\n');
  return [
    for (final key in _messages(template).keys)
      if (!RegExp('\\b${RegExp.escape(key)}\\b').hasMatch(code))
        '$templateName: `$key` is not used by any code',
  ];
}

bool _sameSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);
