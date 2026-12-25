// Writes the Content-Security-Policy into the built web app.
//
//   dart run tool/web_csp.dart <build folder>           writes its index.html
//   dart run tool/web_csp.dart --check <build folder>   fails when it has none
//
// The policy allows the app's own files and connections to the origin the app was
// loaded from, which is where its API is. Nothing else loads and nothing else is
// talked to: no third-party script, font, frame or server. The tag makes the policy
// hold on any host; what a tag cannot say (`frame-ancestors`) the server sends as a
// header.
import 'dart:io';

const _marker = 'http-equiv="Content-Security-Policy"';

void main(List<String> arguments) {
  final check = arguments.firstOrNull == '--check';
  final folders = arguments.skip(check ? 1 : 0).toList();
  if (folders.length != 1) {
    stderr.writeln(
      'usage: dart run tool/web_csp.dart [--check] <build folder>\n'
      'The policy names no other origin: the app talks to its own.',
    );
    exitCode = 64;
    return;
  }
  final index = File('${folders.single}/index.html');
  if (!index.existsSync()) {
    stderr.writeln(
      'frontend: ${index.path} is missing. Run: make -C frontend build-web',
    );
    exitCode = 1;
    return;
  }
  if (check) {
    final expectedTag = '<meta $_marker content="${contentSecurityPolicy()}">';
    if (!index.readAsStringSync().contains(expectedTag)) {
      stderr.writeln(
        'frontend: ${index.path} does not match the expected Content-Security-Policy.',
      );
      exitCode = 1;
    }
    return;
  }
  index.writeAsStringSync(
    withPolicy(index.readAsStringSync(), contentSecurityPolicy()),
  );
}

/// The policy of the web app: its own origin, for everything.
String contentSecurityPolicy() => [
  "default-src 'self'",
  // Flutter's renderer is WebAssembly; compiling it needs this keyword. No inline
  // script and no eval.
  "script-src 'self' 'wasm-unsafe-eval'",
  // Flutter sets inline styles on its own elements.
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:",
  "font-src 'self'",
  // The API, the relay of the app's diagnostics, the fallback fonts: all one origin.
  "connect-src 'self'",
  "worker-src 'self' blob:",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'none'",
].join('; ');

/// [html] with [policy] as the first tag of its head, replacing an earlier one.
String withPolicy(String html, String policy) {
  final tag = '<meta $_marker content="$policy">';
  final existing = RegExp('<meta $_marker content="[^"]*">\\s*');
  final cleaned = html.replaceAll(existing, '');
  final head = RegExp('<head[^>]*>').firstMatch(cleaned);
  if (head == null) throw const FormatException('index.html has no <head>');
  return cleaned.replaceRange(head.end, head.end, '\n  $tag');
}
