import 'package:garrison/domain/models/server_address.dart';
import 'package:garrison/utils/result.dart';
import 'package:garrison/utils/server_url_policy.dart';
import 'package:meta/meta.dart';

final _scheme = RegExp('^[a-zA-Z][a-zA-Z0-9+.-]*://');

/// Reads the address of a garrison server as a person types it.
///
/// The address is `https`, with a host and maybe a port and a path (a server behind a
/// path prefix); it has no user, query or fragment. Text without a scheme gets
/// `https://`, and trailing slashes are dropped. `http` is accepted only for this
/// machine (plus `10.0.2.2` on Android), and only when the build is not a [release].
///
/// This checks the form only: whether a garrison server answers there is asked next.
/// The failure is an [InvalidServerAddress].
@useResult
Result<Uri> parseServerUrl(
  String text, {
  required bool release,
  bool? allowEmulatorHost,
}) {
  final typed = text.trim();
  if (typed.isEmpty) return _refused(ServerAddressProblem.empty);
  if (notInServerUrl.hasMatch(typed)) {
    return _refused(ServerAddressProblem.malformed);
  }
  final address = _scheme.hasMatch(typed) ? typed : 'https://$typed';
  // Everything up to the path. A user ends with `@`, even an empty one.
  final authority = address
      .substring(address.indexOf('://') + 3)
      .split(RegExp('[/?#]'))
      .first;
  final url = Uri.tryParse(address);
  if (url == null ||
      (url.scheme != 'https' && url.scheme != 'http') ||
      url.host.isEmpty ||
      // A name outside ASCII, which `Uri` escapes and no resolver knows.
      url.host.contains('%') ||
      authority.contains('@') ||
      url.port < 1 ||
      url.port > 65535 ||
      url.hasQuery ||
      url.hasFragment) {
    return _refused(ServerAddressProblem.malformed);
  }
  if (url.scheme == 'http' &&
      !isAllowedHttpServerHost(
        url.host,
        release: release,
        allowEmulatorHost: allowEmulatorHost,
      )) {
    return _refused(ServerAddressProblem.notSecure);
  }
  return Result.ok(
    Uri(
      scheme: url.scheme,
      host: url.host,
      port: url.hasPort ? url.port : null,
      path: url.path.replaceFirst(RegExp(r'/+$'), ''),
    ),
  );
}

@useResult
Result<Uri> _refused(ServerAddressProblem problem) =>
    Result.failure(InvalidServerAddress(problem));
