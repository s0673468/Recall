// Bug hunt 2026-12-10 (reminders): made-up session, snapshot and counts only.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/core/background/android_reminder_proof.dart';
import 'package:health_anki_flutter/core/config/recall_config.dart';
import 'package:health_anki_flutter/features/reminders/application/recall_reminder_auth.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bughunt reminders: a "0 due" count read in the morning cannot prove '
      'that nothing is due at the evening reminder', () async {
    const config = RecallConfig(
      url: 'https://fixture.invalid',
      anonKey: 'fixture',
    );
    const owner = 'fixture-owner';
    // 08:00 in Sao Paulo. deck_counts counts `due <= now()`: nothing yet.
    final morning = DateTime.utc(2026, 12, 10, 11);
    // A made-up review card he last answered at 15:00 a few days ago falls
    // due today at 15:00 Sao Paulo (FSRS keeps the exact time of day).
    final cardDue = DateTime.utc(2026, 12, 10, 18);
    // 19:00 in Sao Paulo: the reminder alarm fires with the app closed.
    final reminderAt = DateTime.utc(2026, 12, 10, 22);
    expect(cardDue.isAfter(morning) && cardDue.isBefore(reminderAt), isTrue);

    final payload = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'exp':
              reminderAt.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
              1000,
        }),
      ),
    );
    final session = Session(
      accessToken: 'fixture.$payload.token',
      refreshToken: 'fixture-refresh',
      tokenType: 'bearer',
      user: User(
        id: owner,
        appMetadata: const {},
        userMetadata: null,
        aud: 'authenticated',
        createdAt: '2026-12-01T00:00:00Z',
      ),
    );

    SharedPreferences.setMockInitialValues({});
    final writer = LocalReviewStore();
    await writer.activateOwner(owner);
    // He opened Recall at 08:00, saw "all done" and closed it. No reviews.
    await writer.saveSnapshot(
      decks: const [],
      queue: const [],
      globalDueCount: 0,
      globalDueUpdatedAt: morning,
    );

    final approved = await verifyAndroidReminderInBackground(
      config: config,
      candidate: {
        'ownerKey': reminderSessionKey(session),
        'dueCount': 0,
        'dueCountUpdatedAt': morning.millisecondsSinceEpoch,
      },
      readSession: (_) async => jsonEncode(session.toJson()),
      clock: () => reminderAt,
    );

    // Approval makes Android treat 0 as verified and drop today's reminder
    // (RecallReminderSchedule.consume returns false for verifiedCount == 0).
    expect(
      approved,
      isFalse,
      reason:
          'an 11-hour-old zero says nothing about cards that fell due since; '
          'the reminder must not be silently dropped',
    );
  });
}
