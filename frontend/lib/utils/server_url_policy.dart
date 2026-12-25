import 'package:flutter/foundation.dart';

/// Hosts treated as this machine for development `http://` server URLs.
const localServerHosts = {'localhost', '127.0.0.1', '::1'};

/// Host alias the Android emulator uses to reach the host machine.
const androidEmulatorServerHost = '10.0.2.2';

/// Whitespace, control characters, or backslash, which [Uri] may read as a slash.
final notInServerUrl = RegExp(r'[\s\x00-\x1f\x7f\\]');

/// Whether plain `http://` is allowed for [host] in this build.
///
/// Release builds never allow `http://`. Non-release builds allow loopback hosts, plus
/// `10.0.2.2` on Android (or when [allowEmulatorHost] is true).
bool isAllowedHttpServerHost(
  String host, {
  required bool release,
  bool? allowEmulatorHost,
}) {
  if (release) return false;
  final emulatorAllowed =
      allowEmulatorHost ?? defaultTargetPlatform == TargetPlatform.android;
  return localServerHosts.contains(host) ||
      (emulatorAllowed && host == androidEmulatorServerHost);
}
