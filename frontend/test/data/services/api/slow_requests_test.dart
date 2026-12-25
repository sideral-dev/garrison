import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/slow_requests.dart';

void main() {
  const threshold = Duration(seconds: 3);

  testWidgets('a request becomes slow after the threshold and recovers', (
    tester,
  ) async {
    final tracker = SlowRequestTracker();
    addTearDown(tracker.dispose);
    final changes = <bool>[];
    tracker.addListener(() => changes.add(tracker.isSlow));

    tracker.started('a');
    await tester.pump(threshold - const Duration(milliseconds: 1));
    expect(tracker.isSlow, isFalse);

    await tester.pump(const Duration(milliseconds: 1));
    expect(tracker.isSlow, isTrue);

    tracker.finished('a');
    expect(tracker.isSlow, isFalse);
    expect(changes, [true, false]);
  });

  testWidgets('a fast request never counts', (tester) async {
    final tracker = SlowRequestTracker();
    addTearDown(tracker.dispose);
    var notified = false;
    tracker.addListener(() => notified = true);

    tracker.started('a');
    await tester.pump(const Duration(seconds: 1));
    tracker.finished('a');
    await tester.pump(threshold);

    expect(tracker.isSlow, isFalse);
    expect(notified, isFalse);
  });

  testWidgets('it stays slow until every slow request has finished', (
    tester,
  ) async {
    final tracker = SlowRequestTracker();
    addTearDown(tracker.dispose);
    var notifications = 0;
    tracker.addListener(() => notifications++);

    tracker
      ..started('a')
      ..started('b');
    await tester.pump(threshold);
    expect(tracker.isSlow, isTrue);

    tracker.finished('a');
    expect(tracker.isSlow, isTrue);
    tracker.finished('b');
    expect(tracker.isSlow, isFalse);
    // Once when it became slow, once when it recovered.
    expect(notifications, 2);
  });

  testWidgets('finishing an unknown request does nothing', (tester) async {
    final tracker = SlowRequestTracker();
    addTearDown(tracker.dispose);
    tracker.finished('never started');
    expect(tracker.isSlow, isFalse);
  });

  testWidgets('disposing cancels the timers of requests in flight', (
    tester,
  ) async {
    final tracker = SlowRequestTracker()..started('a');
    tracker.dispose();
    // A pending timer would fail the test when it ends.
    await tester.pump(threshold);
    expect(tracker.isSlow, isFalse);
  });
}
