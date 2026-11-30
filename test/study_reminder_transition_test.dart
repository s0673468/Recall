import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/reminders/application/recall_reminder_auth.dart';
import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';

import 'support/recall_acceptance_fixture.dart';

/// Android's alarm and stored values survive a process kill. Its independent
/// owner proof does not. The Kotlin receiver tests exercise real preferences.
class _Alarm implements StudyReminderPlatform {
  String? storedOwner;
  String? countOwner;
  String? proof;
  int? storedCount;
  bool armed = false;
  Future<void> Function()? beforeOwnerWrite;
  Future<void> Function()? beforeCountWrite;

  @override
  Future<void> setOwner(String? ownerKey) async {
    await beforeOwnerWrite?.call();
    proof = ownerKey;
    storedOwner = ownerKey;
    countOwner = null;
    storedCount = null;
  }

  @override
  Future<void> invalidateCount() async {
    await beforeCountWrite?.call();
    countOwner = null;
    storedCount = null;
  }

  void restart() => proof = null;

  String? fire() {
    final due = count;
    if (!armed || due == 0) return null;
    return due == null ? 'generic' : '$due cards due';
  }

  int? get count => proof != null && proof == storedOwner && proof == countOwner
      ? storedCount
      : null;

  @override
  Future<void> apply(
    StudyReminderSettings settings, {
    required int? dueCount,
    required bool studiedToday,
    DateTime? dueCountUpdatedAt,
    String? ownerKey,
  }) async {
    if (ownerKey != storedOwner) return;
    armed = settings.enabled;
    countOwner = proof == ownerKey ? proof : null;
    storedCount = countOwner == null ? null : dueCount;
  }

  @override
  Future<void> cancel() async => armed = false;

  @override
  Future<void> openNotificationSettings() async {}

  @override
  Future<bool> requestPermission() async => true;
}

Session _session(String owner) => Session(
  accessToken: 'synthetic',
  tokenType: 'bearer',
  user: User(
    id: owner,
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: '2026-10-23T12:00:00Z',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const a = 'synthetic-a';
  const b = 'synthetic-b';
  final now = DateTime.utc(2026, 10, 23, 18);

  setUp(
    () => SharedPreferences.setMockInitialValues({
      'recall_study_reminder_enabled:$a': true,
      'recall_study_reminder_enabled:$b': true,
    }),
  );

  for (final operation in ['sign-in', 'switch', 'sign-out', 'sync', 'rating']) {
    test(
      '$operation remains safe at every alarm and restart boundary',
      () async {
        final random = Random(414);
        for (var restart = -1; restart < 5; restart++) {
          final platform = _Alarm()..armed = true;
          final reminder = StudyReminderController(
            platform: platform,
            clock: () => now,
          );
          try {
            final changesOwner =
                operation.startsWith('sign') || operation == 'switch';
            final oldOwner = operation == 'sign-in' ? null : a;
            final newOwner = operation == 'sign-out'
                ? null
                : (changesOwner ? b : a);
            final oldCount = operation == 'sync' ? 0 : random.nextInt(20) + 1;
            final newCount = operation == 'rating'
                ? 0
                : random.nextInt(20) + 21;
            Session? current = oldOwner == null ? null : _session(oldOwner);
            int? snapshot = oldOwner == null ? null : oldCount;
            final auth = RecallReminderAuth(
              reminder: reminder,
              readSession: () => current,
            );

            Future<void> reconcile() => reminder.reconcile(
              ownerId: current!.user.id,
              dueCount: snapshot,
              dueCountUpdatedAt: now,
              lastReviewedAt: null,
              reviewActivityKnown: true,
            );

            if (oldOwner != null) {
              await reminder.activateOwner(oldOwner);
              await reconcile();
            }

            var step = 0;
            var expectedProof = oldOwner != null;
            void fire({required bool countReady}) {
              if (step == restart) {
                platform.restart();
                expectedProof = false;
              }
              final expected = expectedProof && countReady ? snapshot : null;
              expect(
                platform.armed,
                isTrue,
                reason: 'step $step, restart $restart',
              );
              expect(
                platform.count,
                expected,
                reason: 'step $step, restart $restart',
              );
              // Android delivers generic when its count is unknown. Only a
              // verified zero may suppress this slot.
              if (platform.count == 0) expect(snapshot, 0);
              step++;
            }

            fire(countReady: true);
            if (changesOwner) {
              await auth.withAuthChange(() async {
                expect(auth.canVerify(current?.user.id ?? a), isFalse);
                expectedProof = false;
                fire(countReady: false);
                current = newOwner == null ? null : _session(newOwner);
                snapshot = newOwner == null ? null : newCount;
                fire(countReady: false);
              });
              if (newOwner != null) {
                expect(auth.canVerify(newOwner), isTrue);
                await reminder.activateOwner(newOwner);
                expectedProof = true;
              }
              fire(countReady: false);
              if (newOwner != null) await reconcile();
              fire(countReady: true);
            } else {
              await reminder.withDueChange(() async {
                fire(countReady: false);
                snapshot = newCount;
                fire(countReady: false);
                await reconcile();
                fire(countReady: false);
              });
              fire(countReady: true);
            }
            expect(step, 5);
          } finally {
            reminder.dispose();
          }
        }
      },
    );
  }

  test(
    'review changes wait for the write and overlap without restoring an older count',
    () async {
      final platform = _Alarm();
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      await reminder.activateOwner(a);

      Future<void> reconcile(int count) => reminder.reconcile(
        ownerId: a,
        dueCount: count,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      await reconcile(0);
      final writeEntered = Completer<void>();
      final releaseWrite = Completer<void>();
      final syncEntered = Completer<void>();
      final endSync = Completer<void>();
      platform.beforeCountWrite = () async {
        if (!writeEntered.isCompleted) writeEntered.complete();
        await releaseWrite.future;
      };
      final syncing = reminder.withDueChange(() async {
        syncEntered.complete();
        await reconcile(12);
        await endSync.future;
      });
      await writeEntered.future;
      expect(syncEntered.isCompleted, isFalse);
      expect(platform.count, 0);
      releaseWrite.complete();
      await syncEntered.future;
      await reminder.withDueChange(() => reconcile(11));
      expect(platform.count, isNull);
      endSync.complete();
      await syncing;
      expect(platform.count, 11);
      expect(platform.armed, isTrue);
    },
  );

  test(
    'the real review load and rating wait before publishing due state',
    () async {
      final platform = _Alarm();
      final dependencies = await createSanitizedAcceptanceDependencies(
        scenario: AcceptanceScenario.rich,
        now: now,
        reminderPlatform: platform,
      );
      addTearDown(dependencies.dispose);
      final reminder = dependencies.studyReminder;
      final controller = dependencies.reviewController;
      await reminder.setEnabled(true);
      Future<void> captureReviewState() => reminder.reconcile(
        ownerId: controller.currentUser!.id,
        dueCount: controller.state.globalDueCount,
        dueCountUpdatedAt: controller.state.globalDueUpdatedAt,
        lastReviewedAt: null,
        reviewActivityKnown: false,
      );
      controller.addListener(() => captureReviewState().ignore());

      await captureReviewState();
      expect(platform.count, isPositive);
      for (final rating in [false, true]) {
        if (rating) {
          controller.flip();
          await captureReviewState();
        }
        final writeEntered = Completer<void>();
        final writeReleased = Completer<void>();
        platform.beforeCountWrite = () async {
          writeEntered.complete();
          await writeReleased.future;
        };
        final previous = controller.state.globalDueCount;
        final reviewsBefore = controller.state.reviewedThisSession;
        final changing = rating
            ? controller.rate(Rating.good)
            : controller.load();
        await writeEntered.future;
        expect(controller.state.globalDueCount, previous);
        expect(platform.count, previous);
        writeReleased.complete();
        await changing;
        if (rating) {
          expect(controller.state.reviewedThisSession, reviewsBefore + 1);
        }
        expect(platform.count, controller.state.globalDueCount);
        expect(platform.armed, isTrue);
      }
    },
  );

  test('an in-flight startup read cannot restore an earlier account', () async {
    final platform = _Alarm();
    final reminder = StudyReminderController(
      platform: platform,
      clock: () => now,
    );
    addTearDown(reminder.dispose);
    final old = _session(a);
    Session? current = old;
    final auth = RecallReminderAuth(
      reminder: reminder,
      readSession: () => current,
    );
    final slowRead = Completer<String?>();
    final restoring = auth.readRestorableSession(() => slowRead.future);

    await reminder.activateOwner(a);
    await auth.withAuthChange(() async {
      current = _session(b);
    });
    slowRead.complete(jsonEncode(old.toJson()));

    expect(await restoring, isNull);
    expect(auth.canVerify(b), isTrue);
    expect(auth.canVerify(a), isFalse);
    expect(platform.count, isNull);
  });

  test(
    'automatic refresh cannot return a result before owner invalidation',
    () async {
      final platform = _Alarm();
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      await reminder.activateOwner(a);
      final before = _session(a);
      Session? current = before;
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => current,
      );
      final writeEntered = Completer<void>();
      final releaseWrite = Completer<void>();
      platform.beforeOwnerWrite = () async {
        writeEntered.complete();
        await releaseWrite.future;
      };
      var requestSent = false;
      final client = RecallReminderAuthClient(
        MockClient((_) async {
          requestSent = true;
          expect(platform.storedOwner, isNull);
          return http.Response('{}', 401);
        }),
        auth,
      );
      addTearDown(client.close);
      final refresh = client.post(
        Uri.parse(
          'https://example.invalid/auth/v1/token?grant_type=refresh_token',
        ),
      );
      await writeEntered.future;
      expect(current, same(before));
      expect(requestSent, isFalse);
      expect(auth.canVerify(a), isFalse);
      releaseWrite.complete();
      await refresh;
      current = null;
      expect(auth.canVerify(a), isFalse);
      expect(platform.armed, isTrue);
    },
  );
}
