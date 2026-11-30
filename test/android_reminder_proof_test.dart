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

  test(
    'saved count requires the same secure session and latest snapshot',
    () async {
      const config = RecallConfig(
        url: 'https://fixture.invalid',
        anonKey: 'fixture',
      );
      const owner = 'fixture-a';
      final updated = DateTime.utc(2026, 11, 30, 21);
      final delivery = updated.add(const Duration(hours: 1));
      Session session(
        String account,
        String token,
        DateTime expiration, {
        bool refreshable = true,
      }) {
        final payload = base64Url.encode(
          utf8.encode(
            jsonEncode({'exp': expiration.millisecondsSinceEpoch ~/ 1000}),
          ),
        );
        return Session(
          accessToken: 'fixture.$payload.$token',
          refreshToken: refreshable ? 'fixture-refresh' : null,
          tokenType: 'bearer',
          user: User(
            id: account,
            appMetadata: const {},
            userMetadata: null,
            aud: 'authenticated',
            createdAt: '2026-11-30T20:00:00Z',
          ),
        );
      }

      SharedPreferences.setMockInitialValues({});
      final writer = LocalReviewStore();
      Future<void> save(String account, int count, {int? deckId}) async {
        await writer.activateOwner(account);
        await writer.saveSnapshot(
          decks: const [],
          queue: const [],
          deckId: deckId,
          globalDueCount: count,
          globalDueUpdatedAt: updated,
        );
      }

      final expiration = delivery;
      final original = session(owner, 'original', expiration);
      var saved = original;
      final candidate = {
        'ownerKey': reminderSessionKey(original),
        'dueCount': 12,
        'dueCountUpdatedAt': updated.millisecondsSinceEpoch,
      };
      Future<bool> verify({
        Map<String, Object>? proof,
        DateTime? now,
        Future<String?> Function(String)? readSession,
      }) => verifyAndroidReminderInBackground(
        config: config,
        candidate: proof ?? candidate,
        readSession: readSession ?? (_) async => jsonEncode(saved.toJson()),
        clock: () => now ?? delivery,
      );

      await save(owner, 12);
      await save('fixture-b', 12);
      expect(
        await verify(now: delivery.subtract(const Duration(minutes: 1))),
        isTrue,
      );
      expect(await verify(), isTrue);
      expect(await verify(proof: {...candidate, 'dueCount': 0}), isFalse);
      saved = session('fixture-b', 'original', expiration);
      expect(await verify(), isFalse);
      saved = session('fixture-b', 'replacement', expiration);
      expect(await verify(), isFalse);
      saved = session(owner, 'refreshed', expiration);
      expect(await verify(), isFalse);
      saved = session(owner, 'original', expiration, refreshable: false);
      expect(await verify(), isFalse);
      saved = original;
      var reads = 0;
      expect(
        await verify(
          readSession: (_) async =>
              ++reads == 1 ? jsonEncode(original.toJson()) : null,
        ),
        isFalse,
      );
      await save(owner, 0, deckId: 42);
      expect(await verify(), isFalse);
      expect(await verify(proof: {...candidate, 'dueCount': 0}), isTrue);
    },
  );
}
