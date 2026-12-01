import 'package:flutter_test/flutter_test.dart';

import 'package:health_anki_flutter/core/widgets/recall_widget_bridge.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';

/// Bug hunt (session), 2026-12-01.
///
/// A direct account switch (Supabase delivers the new account's session
/// without an intermediate signed-out state; the controller handles exactly
/// this case in `_onAuthChanged`) leaves account A's due count on the
/// home-screen widget. The new owner's state starts with no verified count
/// (`globalDueCount == null`), so the publisher returns early: no clear, no
/// update. Until B's first verified count arrives (never, while offline) the
/// widget shows A's number to B.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'bughunt session: direct switch to another account clears the previous '
    "account's widget count before the new count is known",
    () async {
      final store = _RecordingWidgetStore();
      final publisher = RecallWidgetPublisher(store: store);
      final now = DateTime.utc(2026, 12, 1, 9);

      await publisher.publish(
        signedIn: true,
        ownerId: 'account-a',
        state: ReviewState(
          loading: false,
          globalDueCount: 42,
          globalDueUpdatedAt: now,
        ),
      );
      expect(store.operations, ['update:42']);

      // Account B is now current; its queue/count has not loaded yet
      // (ReviewController resets to `ReviewState(loading: false)`).
      await publisher.publish(
        signedIn: true,
        ownerId: 'account-b',
        state: const ReviewState(loading: false),
      );

      // Expected: A's count is withdrawn from the native widget.
      // Observed on origin/main: operations stay ['update:42'].
      expect(
        store.operations.last,
        'clear',
        reason:
            "account B's widget still shows account A's due count: "
            '${store.operations}',
      );
    },
  );
}

class _RecordingWidgetStore implements RecallWidgetStore {
  final operations = <String>[];

  @override
  Future<void> clear() async => operations.add('clear');

  @override
  Future<void> update(RecallWidgetSnapshot snapshot) async =>
      operations.add('update:${snapshot.dueCount}');
}
