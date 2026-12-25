// Generates lib/l10n/app_en_XA.arb, the pseudo-language, from the English file: every
// letter accented and every text bracketed and padded by 30%.
//
//   dart run tool/pseudo_l10n.dart          writes the file
//   dart run tool/pseudo_l10n.dart --check  fails when the file is stale
import 'dart:convert';
import 'dart:io';

const sourcePath = 'lib/l10n/app_en.arb';
const outputPath = 'lib/l10n/app_en_XA.arb';

void main(List<String> arguments) {
  final generated = pseudoArb(File(sourcePath).readAsStringSync());
  final output = File(outputPath);
  if (!arguments.contains('--check')) {
    output.writeAsStringSync(generated);
    return;
  }
  if (!output.existsSync() || output.readAsStringSync() != generated) {
    output.writeAsStringSync(generated);
    stderr.writeln(
      'frontend: $outputPath was stale. It is regenerated now: review it and run '
      'the check again.',
    );
    exitCode = 1;
  }
}

/// The pseudo-language ARB file for the English one in [source].
String pseudoArb(String source) {
  final english = switch (jsonDecode(source)) {
    final Map<String, Object?> map => map,
    _ => throw const FormatException('ARB file must be a JSON object'),
  };
  final pseudo = <String, Object?>{'@@locale': 'en_XA'};
  for (final MapEntry(:key, :value) in english.entries) {
    if (key.startsWith('@')) continue;
    if (value is! String) throw FormatException('"$key" is not a text');
    pseudo[key] = pseudoText(value);
  }
  return '${const JsonEncoder.withIndent('  ').convert(pseudo)}\n';
}

const _accented = {
  'a': 'á',
  'e': 'é',
  'i': 'í',
  'o': 'ö',
  'u': 'ü',
  'c': 'ç',
  'n': 'ñ',
  'y': 'ý',
  'A': 'Á',
  'E': 'É',
  'I': 'Í',
  'O': 'Ö',
  'U': 'Ü',
  'C': 'Ç',
  'N': 'Ñ',
  'Y': 'Ý',
};

/// Accents [text] outside its `{placeholders}`, then brackets and pads it.
String pseudoText(String text) {
  final out = StringBuffer('[');
  var depth = 0;
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    if (char == '{') depth++;
    out.write(depth == 0 ? _accented[char] ?? char : char);
    if (char == '}') depth--;
  }
  out
    ..write('~' * (text.length * 0.3).ceil())
    ..write(']');
  return out.toString();
}
