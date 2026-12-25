import 'package:meta/meta.dart';

/// Which garrison server this app talks to.
@immutable
sealed class ServerState {
  const new();
}

/// The stored choice has not been read yet.
final class const ServerLoading() extends ServerState;

/// No server is chosen: the person must name one.
final class const NoServer() extends ServerState;

/// The app talks to the server at [url], which has no trailing slash.
final class const ServerChosen(final Uri url) extends ServerState {
  @override
  bool operator ==(Object other) => other is ServerChosen && other.url == url;

  @override
  int get hashCode => Object.hash(ServerChosen, url);
}
