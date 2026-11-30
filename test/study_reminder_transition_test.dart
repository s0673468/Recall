import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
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
  Map<String, Object?>? candidate;
  Future<void> Function()? beforeOwnerWrite;
  Future<void> Function()? beforeCountWrite;

  @override
  Future<void> setOwner(String? ownerKey) async {
    await beforeOwnerWrite?.call();
    proof = ownerKey;
    storedOwner = ownerKey;
    countOwner = null;
    storedCount = null;
    candidate = null;
  }

  @override
  Future<void> invalidateCount() async {
    await beforeCountWrite?.call();
    countOwner = null;
    storedCount = null;
    candidate = null;
  }

  void restart() => proof = null;

  String? fire({required bool approved}) {
    final due = approved ? count : null;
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
    candidate = storedCount == null
        ? null
        : {
            'ownerKey': countOwner,
            'dueCount': storedCount,
            'dueCountUpdatedAt': dueCountUpdatedAt?.millisecondsSinceEpoch,
          };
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
              final approved = auth.verifyDelivery(platform.candidate);
              final delivered = approved ? platform.count : null;
              expect(
                delivered,
                expected,
                reason: 'step $step, restart $restart',
              );
              expect(platform.fire(approved: approved), switch (expected) {
                null => 'generic',
                0 => null,
                _ => '$expected cards due',
              });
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
              final oldCandidate = platform.candidate;
              await reminder.withDueChange(() async {
                expect(auth.verifyDelivery(oldCandidate), isFalse);
                fire(countReady: false);
                snapshot = newCount;
                expect(auth.verifyDelivery(oldCandidate), isFalse);
                fire(countReady: false);
                await reconcile();
                fire(countReady: false);
              });
              await reconcile();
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
    'a sync without state notifications restores the current due count',
    () async {
      final platform = _Alarm();
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      await reminder.activateOwner(a);
      await reminder.reconcile(
        ownerId: a,
        dueCount: 12,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      final candidate = platform.candidate;
      await reminder.withDueChange(
        () async {},
        readCurrentCount: (ownerId) {
          expect(ownerId, a);
          return (count: 12, updatedAt: now);
        },
      );
      // The next queued operation waits for the sync's reminder work.
      await reminder.setTime(hour: 19, minute: 0);
      expect(platform.count, 12);
      expect(reminder.canDeliverCount(a, candidate), isTrue);
    },
  );

  test(
    'overlapping changes deny old delivery proof while a native write hangs',
    () async {
      final platform = _Alarm();
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => _session(a),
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
      final oldCandidate = platform.candidate;
      expect(auth.verifyDelivery(oldCandidate), isTrue);

      final releaseWrite = Completer<void>();
      final endSync = Completer<void>();
      platform.beforeCountWrite = () => releaseWrite.future;
      final syncing = reminder.withDueChange(() => endSync.future);
      await reminder.withDueChange(() async {});
      expect(platform.count, 0);
      expect(auth.verifyDelivery(oldCandidate), isFalse);

      releaseWrite.complete();
      endSync.complete();
      await syncing;
      await reconcile(11);
      expect(platform.count, 11);
      expect(auth.verifyDelivery(oldCandidate), isFalse);
      expect(auth.verifyDelivery(platform.candidate), isTrue);
    },
  );

  test(
    'the real review load, sync, and rating survive failed or hung reminder I/O',
    () async {
      for (final hangs in [false, true]) {
        final platform = _Alarm();
        final dependencies = await createSanitizedAcceptanceDependencies(
          scenario: AcceptanceScenario.rich,
          now: now,
          reminderPlatform: platform,
        );
        try {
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

          final writeEntered = Completer<void>();
          final releaseWrite = Completer<void>();
          platform.beforeCountWrite = () async {
            if (!writeEntered.isCompleted) writeEntered.complete();
            if (hangs) {
              await releaseWrite.future;
            } else {
              throw StateError('synthetic reminder failure');
            }
          };
          try {
            final loading = controller.load();
            await writeEntered.future;
            await loading;
            await controller.syncPending();
            controller.flip();
            final reviewsBefore = controller.state.reviewedThisSession;
            await controller.rate(Rating.good);
            expect(controller.state.reviewedThisSession, reviewsBefore + 1);
            expect(releaseWrite.isCompleted, isFalse);
          } finally {
            releaseWrite.complete();
          }
          await captureReviewState();
          expect(platform.count, controller.state.globalDueCount);
          expect(platform.armed, isTrue);
        } finally {
          dependencies.dispose();
        }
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
}
