// Writes a `.gz` file next to every file of the web build that is worth compressing.
//
//   dart run tool/web_gzip.dart <build folder>
//
// The API serves the web build and sends the `.gz` file to a client that accepts gzip:
// it compresses nothing while it answers. A file gets a `.gz` when its kind compresses
// (code, text, the WebAssembly modules, uncompressed fonts) and the result is smaller.
// Formats that are compressed already (woff2, png) get none.
import 'dart:io';

/// The extensions of files that are text, code or data that deflate shrinks.
const compressible = {
  'bin',
  'css',
  'frag',
  'html',
  'js',
  'json',
  'map',
  'mjs',
  'otf',
  'svg',
  'symbols',
  'ttf',
  'txt',
  'wasm',
  'xml',
};

void main(List<String> arguments) {
  if (arguments.length != 1) {
    stderr.writeln('usage: dart run tool/web_gzip.dart <directory>');
    exitCode = 64;
    return;
  }
  final root = Directory(arguments.single);
  if (!root.existsSync()) {
    stderr.writeln(
      'frontend: ${root.path} is missing. Run: make -C frontend build-web',
    );
    exitCode = 1;
    return;
  }
  final written = gzipTree(root);
  stdout.writeln('web build: ${written.length} files have a .gz next to them');
}

/// The licence texts of the packages: a large text file that the build names without
/// an extension, `NOTICES` or `NOTICES.<content hash>`.
final _notices = RegExp(r'^NOTICES(\.[0-9a-f]{8})?$');

/// Whether a file named [path] is of a kind that compresses.
bool isCompressible(String path) {
  final name = path.split(RegExp(r'[/\\]')).last;
  if (_notices.hasMatch(name)) return true;
  final dot = name.lastIndexOf('.');
  return dot > 0 &&
      compressible.contains(name.substring(dot + 1).toLowerCase());
}

/// Writes `<file>.gz` for every compressible file below [root] that gets smaller, and
/// removes every `.gz` that has no such file any more. Returns the paths written,
/// sorted.
List<String> gzipTree(Directory root) {
  final files = root
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .toList();
  // What an earlier run left: every `.gz` is written again or goes.
  for (final file in files) {
    if (file.path.endsWith('.gz')) file.deleteSync();
  }
  final written = <String>[];
  for (final file in files) {
    if (file.path.endsWith('.gz') || !isCompressible(file.path)) continue;
    final bytes = file.readAsBytesSync();
    final compressed = GZipCodec(level: ZLibOption.maxLevel).encode(bytes);
    if (compressed.length >= bytes.length) continue;
    File('${file.path}.gz').writeAsBytesSync(compressed);
    written.add('${file.path}.gz');
  }
  return written..sort();
}
