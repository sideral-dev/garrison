import 'dart:async';

import 'package:flutter/foundation.dart';

/// A tracker that times API requests and notifies listeners while one has been in
/// flight for too long.
///
/// The API client reports every request to it; the slow-connection notice listens.
final class SlowRequestTracker({
  final Duration threshold = const Duration(seconds: 3),
}) extends ChangeNotifier {
  final Map<Object, Timer> _pending = {};
  final Set<Object> _slow = {};
  bool _isSlow = false;

  /// Whether at least one request has run for longer than [threshold].
  bool get isSlow => _isSlow;

  /// Starts timing the request [id].
  void started(Object id) {
    _pending[id] = Timer(threshold, () {
      _pending.remove(id);
      _slow.add(id);
      _publish();
    });
  }

  /// Stops timing the request [id] after it gets a response or fails.
  void finished(Object id) {
    _pending.remove(id)?.cancel();
    if (_slow.remove(id)) _publish();
  }

  void _publish() {
    if (_isSlow == _slow.isNotEmpty) return;
    _isSlow = _slow.isNotEmpty;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final timer in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
    super.dispose();
  }
}
