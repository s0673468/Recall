// Found by the sync bug hunt (2026-12-01, SYNC-1): a late older review whose
// log append failed was counted again on retry.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/data/review_replay.dart';

import 'support/recall_test_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  ReviewCard studied() => testCard(
    id: 5,
    state: 2,
    stability: 10,
    difficulty: 5,
    reps: 3,
    lapses: 1,
    due: DateTime.utc(2026, 6, 1),
    lastReview: DateTime.utc(2026, 5, 25),
    cloudSeen: true,
  );

  Map<String, dynamic> event(
    String device,
    DateTime at, {
    bool lapsed = false,
  }) => {
    'card_id': 5,
    'guid': 'g5',
    'stability': 5.0,
    'difficulty': 5.0,
    'due': at.add(const Duration(days: 10)).toIso8601String(),
    'state': lapsed ? 3 : 2,
    'reps': 4,
    'lapses': lapsed ? 2 : 1,
    'last_review': at.toIso8601String(),
    'rating': lapsed ? 1 : 3,
    'device': device,
    'client_id': '$device-event-1',
    'lapsed': lapsed,
  };

  test('late (older) review retried after failed log insert '
      'is counted once', () async {
    final evening = event('ipad', DateTime.utc(2026, 6, 10, 17));
    final morning = event('phone', DateTime.utc(2026, 6, 10, 9), lapsed: true);
    final api = FakeRecallApi([studied()]);
    await api.applyReview(evening); // newer review lands first: reps 4
    expect(api.server.cards[5]!.reps, 4);

    // The older morning review flushes late. Its counters-only merge lands,
    // then the review_log insert fails, so the outbox keeps the entry.
    api.failLogInsert = true;
    await expectLater(api.applyReview(morning), throwsA(isA<StateError>()));
    expect(api.server.cards[5]!.reps, 5);
    expect(api.server.cards[5]!.lapses, 2);

    // Outbox retry of the very same entry.
    api.failLogInsert = false;
    await api.applyReview(morning);

    // Two real reviews on top of reps=3 -> 5; one lapse -> 2.
    expect(api.server.cards[5]!.reps, 5, reason: 'retry re-counted the rep');
    expect(api.server.cards[5]!.lapses, 2, reason: 'retry re-counted lapse');
  });

  test('a different late review on the same card still counts', () async {
    final evening = event('ipad', DateTime.utc(2026, 6, 10, 17));
    final morning = event('phone', DateTime.utc(2026, 6, 10, 9));
    final noon = {
      ...event('phone', DateTime.utc(2026, 6, 10, 12)),
      'client_id': 'phone-event-2',
    };
    final api = FakeRecallApi([studied()]);
    await api.applyReview(evening);
    api.failLogInsert = true;
    await expectLater(api.applyReview(morning), throwsA(isA<StateError>()));
    api.failLogInsert = false;
    await api.applyReview(morning);
    await api.applyReview(noon);

    // Three real reviews on top of reps=3, each logged once.
    expect(api.server.cards[5]!.reps, 6);
    expect(api.server.reviewLog, hasLength(3));
  });

  test('the merge memory forgets a review once its log lands', () {
    final memory = ReviewMergeMemory();
    final entry = event('phone', DateTime.utc(2026, 6, 10, 9));
    memory.remember(entry);
    expect(memory.contains(entry), isTrue);
    expect(memory.contains({...entry, 'client_id': 'phone-event-2'}), isFalse);
    memory.forget(entry);
    expect(memory.contains(entry), isFalse);
  });
}
