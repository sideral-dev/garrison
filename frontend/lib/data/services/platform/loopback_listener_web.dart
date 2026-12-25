import 'package:garrison/data/services/platform/loopback_listener.dart';

/// Returns null because a browser page cannot listen on loopback.
///
/// The web app never calls this: its single sign-on redirects the page itself.
Future<LoopbackCallback?> listenForCallback({
  required String path,
  required String page,
}) async => null;
