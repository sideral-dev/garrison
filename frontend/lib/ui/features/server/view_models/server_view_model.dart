import 'package:flutter/foundation.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/utils/command.dart';

/// State and actions of the server screen.
final class ServerViewModel({required final ServerRepository _server})
    extends ChangeNotifier {
  this {
    connect.addListener(notifyListeners);
  }

  /// Checks the address the person typed and chooses it when a garrison server
  /// answers there.
  ///
  /// The router then leaves the screen.
  late final Command1<Uri, String> connect = Command1(_server.choose);

  /// Whether the address is being checked.
  bool get isConnecting => connect.isRunning;

  /// Why the last address was not taken.
  Exception? get error => connect.error;

  @override
  void dispose() {
    connect.dispose();
    super.dispose();
  }
}
