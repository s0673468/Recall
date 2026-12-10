// Bug hunt 2026-12-10 (reminders): made-up cards, in-process fake API only.
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';

import 'support/recall_test_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'bughunt reminders: a reload whose upload fails keeps subtracting the '
    'review still waiting in the outbox from the reminder/widget due count',
    () async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.utc(2026, 12, 10, 15);
      final due = now.subtract(const Duration(hours: 1));
      final api =
          FakeRecallApi(
              [
                testCard(id: 1, state: 2, due: due, lastReview: due),
                testCard(id: 2, state: 2, due: due, lastReview: due),
              ],
              decks: const [DeckRow(deckId: 1, name: 'Synthetic')],
            )
            // The server has not received the review, so its aggregate still
            // counts both cards as due.
            ..deckCounts = const {1: (due: 2, neu: 0)};
      final store = LocalReviewStore();
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.state.globalDueCount, 2);

      // Uploads fail (flaky link / server 5xx on apply_review) while reads work.
      api.failApplyReview = true;
      controller.flip();
      await controller.rate(Rating.good);
      await controller.syncPending();
      expect(await store.outbox(), hasLength(1));
      expect(controller.state.globalDueCount, 1);

      // Pull-to-refresh / app resume: the flush fails again, reads succeed.
      await controller.refresh();

      expect(await store.outbox(), hasLength(1), reason: 'review still unsent');
      // Study already hides the rated card; only one card is really left.
      expect(controller.state.queue.map((c) => c.id), isNot(contains(1)));
      expect(
        controller.state.globalDueCount,
        1,
        reason:
            'the unsent review must stay subtracted exactly once; the reminder '
            'and widget otherwise announce a card that is already done',
      );
    },
  );
}
