// Bug hunt 2026-12-10 (reminders): made-up decks, in-process fake API only.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/offline_deck_counts.dart';

import 'support/recall_test_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bughunt reminders: offline deck counts saved before Sao Paulo midnight '
      'are not shown as the new study day counts', () async {
    SharedPreferences.setMockInitialValues({});
    // 23:30 in Sao Paulo on Dec 10: today's new-card limit is used up.
    var now = DateTime.utc(2026, 12, 11, 2, 30);
    final store = LocalReviewStore();
    final api = FakeRecallApi([])..deckCounts = {41: (due: 3, neu: 0)};
    final counts = OfflineDeckCounts(api: api, store: store, clock: () => now);
    expect(await counts.load(offline: false), {41: (due: 3, neu: 0)});

    // 08:00 in Sao Paulo on Dec 11, phone offline. A new study day started:
    // the new-card limit reset and more cards fell due overnight. The saved
    // aggregate cannot know today's numbers.
    now = DateTime.utc(2026, 12, 11, 11);
    api.failDeckCounts = true;

    Object? result;
    try {
      result = await counts.load(offline: true);
    } catch (error) {
      result = error;
    }
    expect(
      result,
      isNot({41: (due: 3, neu: 0)}),
      reason:
          'yesterday\'s count (0 new, 3 due) must not be presented as today\'s; '
          'unknown should stay unknown (error), like a missing saved copy',
    );
  });
}
