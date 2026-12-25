// Runs dart_code_linter's `metrics` command without its check for a newer version.
//
//   dart run tool/lint_metrics.dart <command> [arguments]
//
// The command asks pub.dev for the package's newest version after every run and has no
// switch for it. The repo's tools contact nothing on their own account (AGENTS.md,
// "Network"), and Renovate is what proposes updates, so here every request the command
// tries to make fails, which it ignores.
// ignore: implementation_imports, the package has no public entry point for its command.
import 'package:dart_code_linter/src/cli/cli_runner.dart';
import 'package:http/http.dart' as http;

Future<void> main(List<String> arguments) =>
    http.runWithClient(() => CliRunner().run(arguments), NoNetworkClient.new);

/// An HTTP client that refuses every request.
final class NoNetworkClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => Future.error(
    http.ClientException('this tool makes no request', request.url),
  );
}
