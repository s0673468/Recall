import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';

class _FakeStudyReminderPlatform implements StudyReminderPlatform {
  bool permissionGranted = true;
  var permissionRequests = 0;
  final applied = <StudyReminderSettings>[];
  final appliedContexts = <({int? dueCount, bool studiedToday})>[];
  DateTime? appliedCountTime;
  var cancellations = 0;
  var settingsOpens = 0;
  Object? cancelError;
  Future<void> Function()? beforeApply;

  int get operationCount =>
      permissionRequests + applied.length + cancellations + settingsOpens;

  @override
  Future<void> setOwner(String? ownerKey) async {}

  @override
  Future<void> invalidateCount() async {}

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return permissionGranted;
  }

  @override
  Future<void> openNotificationSettings() async => settingsOpens++;

  @override
  Future<void> apply(
    StudyReminderSettings settings, {
    required int? dueCount,
    required bool studiedToday,
    DateTime? dueCountUpdatedAt,
    String? ownerKey,
  }) async {
    applied.add(settings);
    appliedCountTime = dueCountUpdatedAt;
    appliedContexts.add((dueCount: dueCount, studiedToday: studiedToday));
    await beforeApply?.call();
  }

  @override
  Future<void> cancel() async {
    cancellations++;
    final error = cancelError;
    if (error != null) throw error;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'signed-out cold start cancels any stale native reminder once',
    () async {
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);

      await controller.initialize(ownerId: null);
      await controller.initialize(ownerId: null);

      expect(platform.cancellations, 1);
      expect(controller.value.enabled, isFalse);
    },
  );

  test('failed signed-out cold-start cancellation remains retryable', () async {
    final platform = _FakeStudyReminderPlatform()
      ..cancelError = StateError('native cancellation failed');
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);

    await expectLater(controller.initialize(ownerId: null), throwsStateError);
    platform.cancelError = null;
    await controller.initialize(ownerId: null);

    expect(platform.cancellations, 2);
  });

  test('enabling requests permission then persists and schedules', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 3,
      dueCountUpdatedAt: controller.clock(),
      lastReviewedAt: DateTime(2026, 8, 4, 12),
      reviewActivityKnown: true,
    );

    final enabled = await controller.setEnabled(true);

    expect(enabled, isTrue);
    expect(controller.value.enabled, isTrue);
    expect(platform.permissionRequests, 1);
    expect(platform.applied.last.enabled, isTrue);
    expect(platform.appliedContexts.last.dueCount, 3);
    expect(platform.appliedContexts.last.studiedToday, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('recall_study_reminder_enabled:user-1'), isTrue);
  });

  test('denied permission never stores a misleading enabled state', () async {
    final platform = _FakeStudyReminderPlatform()..permissionGranted = false;
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');

    final enabled = await controller.setEnabled(true);

    expect(enabled, isFalse);
    expect(controller.value.enabled, isFalse);
    expect(platform.applied.last.enabled, isFalse);
  });

  test('notification recovery opens platform settings', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);

    await controller.openNotificationSettings();

    expect(platform.settingsOpens, 1);
  });

  test('time changes reschedule the enabled reminder', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 3,
      lastReviewedAt: DateTime(2026, 8, 4, 12),
      reviewActivityKnown: true,
    );
    await controller.setEnabled(true);

    await controller.setTime(hour: 20, minute: 45);

    expect(controller.value.hour, 20);
    expect(controller.value.minute, 45);
    expect(platform.applied.last.hour, 20);
    expect(platform.applied.last.minute, 45);
  });

  test(
    'sign-out cancellation keeps the preference for the next sign-in',
    () async {
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);
      await controller.initialize(ownerId: 'user-1');
      await controller.setEnabled(true);

      final cancellationsBeforeRelease = platform.cancellations;
      await controller.releaseOwner();

      expect(platform.cancellations, cancellationsBeforeRelease + 1);
      expect(controller.value.enabled, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('recall_study_reminder_enabled:user-1'), isTrue);
    },
  );

  test('switching accounts never reuses another account reminder', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.setEnabled(true);

    await controller.activateOwner('user-2');

    expect(controller.value.enabled, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('recall_study_reminder_enabled:user-1'), isTrue);
    expect(prefs.getBool('recall_study_reminder_enabled:user-2'), isNull);
  });

  test(
    'repeated activation for one account preserves reconciled signals',
    () async {
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);
      await controller.initialize(ownerId: 'user-1');
      await controller.reconcile(
        ownerId: 'user-1',
        dueCount: 3,
        lastReviewedAt: DateTime(2026, 8, 4, 12),
        reviewActivityKnown: true,
      );
      await controller.setEnabled(true);
      final cancellationsBeforeRepeat = platform.cancellations;

      await controller.activateOwner('user-1');
      await controller.reconcile(
        ownerId: 'user-1',
        dueCount: 3,
        lastReviewedAt: DateTime(2026, 8, 4, 12),
        reviewActivityKnown: true,
      );

      expect(platform.cancellations, cancellationsBeforeRepeat);
      expect(platform.applied.last.enabled, isTrue);
    },
  );

  test('only a fresh zero is sent to a scheduled reminder', () async {
    final platform = _FakeStudyReminderPlatform();
    final now = DateTime.utc(2026, 10, 23, 18);
    final controller = StudyReminderController(
      platform: platform,
      clock: () => now,
    );
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.setEnabled(true);
    final cancellations = platform.cancellations;

    for (final stamp in <DateTime?>[
      null,
      now,
      now.subtract(const Duration(days: 1)),
    ]) {
      await controller.reconcile(
        ownerId: 'user-1',
        dueCount: 0,
        dueCountUpdatedAt: stamp,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      expect(platform.applied.last.enabled, isTrue);
      expect(platform.appliedContexts.last.dueCount, stamp == now ? 0 : null);
      expect(platform.appliedCountTime, stamp == now ? now : null);
    }
    expect(platform.cancellations, cancellations);
  });

  testWidgets('only Android drops a stale positive reminder count', (
    tester,
  ) async {
    for (final target in [TargetPlatform.android, TargetPlatform.linux]) {
      debugDefaultTargetPlatformOverride = target;
      var now = DateTime.utc(2027, 1, 1, 2, 59, 59);
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      try {
        const owner = 'synthetic-owner';
        const count = 7;
        final staleCount = target == TargetPlatform.android ? null : count;
        await controller.activateOwner(owner);
        await controller.setEnabled(true);
        final beforeMidnight = now;

        Future<void> reconcile(DateTime? updatedAt) => controller.reconcile(
          ownerId: owner,
          dueCount: count,
          dueCountUpdatedAt: updatedAt,
          lastReviewedAt: beforeMidnight,
          reviewActivityKnown: true,
        );

        for (final stamp in [
          null,
          now.subtract(const Duration(hours: 13)),
          now.subtract(const Duration(days: 1)),
        ]) {
          await reconcile(stamp);
          expect(platform.appliedContexts.last.dueCount, staleCount);
        }
        await reconcile(now);
        expect(platform.appliedContexts.last.dueCount, count);
        expect(platform.appliedContexts.last.studiedToday, isTrue);

        now = DateTime.utc(2027, 1, 1, 3);
        await tester.pump(const Duration(seconds: 1, milliseconds: 1));
        expect(platform.appliedContexts.last.dueCount, staleCount);
        expect(platform.appliedContexts.last.studiedToday, isFalse);
      } finally {
        controller.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    }
  });

  test(
    'an enabled reminder can be scheduled with unknown review activity',
    () async {
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);
      await controller.initialize(ownerId: 'user-1');
      await controller.setEnabled(true);

      await controller.reconcile(
        ownerId: 'user-1',
        dueCount: null,
        lastReviewedAt: null,
        reviewActivityKnown: false,
      );

      expect(platform.appliedContexts.single, (
        dueCount: null,
        studiedToday: false,
      ));
    },
  );

  test(
    'a new owner starts with a generic reminder after another owner had zero',
    () async {
      SharedPreferences.setMockInitialValues({
        'recall_study_reminder_enabled:sample-a': true,
        'recall_study_reminder_enabled:sample-b': true,
      });
      final platform = _FakeStudyReminderPlatform();
      final now = DateTime.utc(2026, 10, 23, 18);
      final controller = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(controller.dispose);
      await controller.activateOwner('sample-a');
      await controller.reconcile(
        ownerId: 'sample-a',
        dueCount: 0,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      expect(platform.appliedContexts.last.dueCount, 0);

      await controller.activateOwner('sample-b');
      await controller.reconcile(
        ownerId: 'sample-a',
        dueCount: 0,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      expect(platform.applied.last.enabled, isTrue);
      expect(platform.appliedContexts.last, (
        dueCount: null,
        studiedToday: false,
      ));
    },
  );

  test(
    'studied today passes suppression while preserving future work',
    () async {
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);
      await controller.initialize(ownerId: 'user-1');
      await controller.setEnabled(true);
      final cancellationsBeforeToday = platform.cancellations;

      await controller.reconcile(
        ownerId: 'user-1',
        dueCount: 4,
        dueCountUpdatedAt: controller.clock(),
        lastReviewedAt: DateTime.now(),
        reviewActivityKnown: true,
      );

      expect(platform.cancellations, cancellationsBeforeToday);
      expect(platform.applied.last.enabled, isTrue);
      expect(platform.appliedContexts.last, (dueCount: 4, studiedToday: true));
    },
  );

  test('unknown due work drops the count from an active reminder', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 3,
      dueCountUpdatedAt: controller.clock(),
      lastReviewedAt: null,
      reviewActivityKnown: true,
    );
    await controller.setEnabled(true);
    expect(platform.appliedContexts.last.dueCount, 3);
    final cancellations = platform.cancellations;

    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: null,
      lastReviewedAt: null,
      reviewActivityKnown: true,
    );
    expect(platform.cancellations, cancellations);
    expect(platform.appliedContexts.last, (
      dueCount: null,
      studiedToday: false,
    ));
  });

  test(
    'the latest owner snapshot supplies the reminder count, even with a short queue',
    () async {
      final platform = _FakeStudyReminderPlatform();
      var now = DateTime.utc(2026, 10, 23, 16);
      final updatedAt = now.subtract(const Duration(minutes: 10));
      final controller = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(controller.dispose);
      final store = LocalReviewStore(androidLocks: false);
      const owner = 'sample-a';
      await store.activateOwner(owner);
      await controller.initialize(ownerId: owner);
      await controller.setEnabled(true);

      final random = Random(12);
      for (var i = 0; i < 40; i++) {
        final due = random.nextInt(20000) + 1;
        await store.saveSnapshot(
          decks: const [],
          queue: const [],
          globalDueCount: due,
          globalDueUpdatedAt: updatedAt,
        );
        final snapshot = (await store.loadSnapshot())!;
        await controller.reconcile(
          ownerId: owner,
          dueCount: snapshot.globalDueCount,
          dueCountUpdatedAt: snapshot.globalDueUpdatedAt,
          lastReviewedAt: null,
          reviewActivityKnown: true,
        );
        expect(platform.appliedContexts.last.dueCount, due);
        expect(platform.appliedCountTime, updatedAt);
      }

      await controller.reconcile(
        ownerId: 'sample-b',
        dueCount: 4,
        dueCountUpdatedAt: updatedAt,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      expect(platform.appliedContexts.last.dueCount, isNot(4));

      now = now.add(const Duration(days: 1));
      await controller.reconcile(
        ownerId: owner,
        dueCount: 0,
        dueCountUpdatedAt: updatedAt,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      expect(platform.appliedContexts.last.dueCount, isNull);
      expect(platform.appliedCountTime, isNull);
    },
  );

  test('disabling forwards cancellation despite remaining work', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 3,
      lastReviewedAt: null,
      reviewActivityKnown: true,
    );
    await controller.setEnabled(true);
    await controller.setEnabled(false);
    expect(platform.applied.last.enabled, isFalse);
    expect(controller.value.enabled, isFalse);
  });

  test('study suppression follows BRT rather than the device date', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(
      platform: platform,
      clock: () => DateTime.utc(2026, 10, 24, 2),
    );
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.setEnabled(true);
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 3,
      lastReviewedAt: DateTime.utc(2026, 10, 23, 22),
      reviewActivityKnown: true,
    );
    expect(platform.appliedContexts.last.studiedToday, isTrue);
  });

  test(
    'due work with no review today schedules the one reminder slot',
    () async {
      final platform = _FakeStudyReminderPlatform();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);
      await controller.initialize(ownerId: 'user-1');
      await controller.setEnabled(true);

      await controller.reconcile(
        ownerId: 'user-1',
        dueCount: 4,
        dueCountUpdatedAt: controller.clock(),
        lastReviewedAt: DateTime.now().subtract(const Duration(days: 1)),
        reviewActivityKnown: true,
      );

      expect(platform.applied.last.enabled, isTrue);
      expect(platform.appliedContexts.last.dueCount, 4);
      expect(platform.appliedContexts.last.studiedToday, isFalse);
    },
  );

  test('time changes reschedule the eligible reminder slot', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 2,
      dueCountUpdatedAt: controller.clock(),
      lastReviewedAt: DateTime.now().subtract(const Duration(days: 1)),
      reviewActivityKnown: true,
    );
    await controller.setEnabled(true);

    await controller.setTime(hour: 20, minute: 45);

    expect(platform.applied.last.hour, 20);
    expect(platform.applied.last.minute, 45);
    expect(platform.appliedContexts.last.dueCount, 2);
  });

  test('forced reconciliation retries after a permission change', () async {
    final platform = _FakeStudyReminderPlatform();
    final controller = StudyReminderController(platform: platform);
    addTearDown(controller.dispose);
    await controller.initialize(ownerId: 'user-1');
    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 2,
      lastReviewedAt: DateTime.now().subtract(const Duration(days: 1)),
      reviewActivityKnown: true,
    );
    await controller.setEnabled(true);
    final appliedBeforeForce = platform.applied.length;

    await controller.reconcile(
      ownerId: 'user-1',
      dueCount: 2,
      lastReviewedAt: DateTime.now().subtract(const Duration(days: 1)),
      reviewActivityKnown: true,
      force: true,
    );

    expect(platform.applied.length, appliedBeforeForce + 1);
  });

  for (final changingSettings in [false, true]) {
    testWidgets(
      'disposal during ${changingSettings ? 'a settings save' : 'reconciliation'} '
      'drops queued work and midnight timers',
      (tester) async {
        final timers = <Timer>[];
        await runZoned(
          () async {
            SharedPreferences.setMockInitialValues({
              'recall_study_reminder_enabled:user-1': true,
            });
            var now = DateTime(2026, 10, 25, 23, 59, 59);
            final platform = _FakeStudyReminderPlatform();
            final controller = StudyReminderController(
              platform: platform,
              clock: () => now,
            );
            addTearDown(controller.dispose);
            await controller.initialize(ownerId: 'user-1');
            await controller.reconcile(
              ownerId: 'user-1',
              dueCount: 3,
              lastReviewedAt: null,
              reviewActivityKnown: true,
            );
            final midnightTimer = timers.singleWhere((timer) => timer.isActive);

            final applyStarted = Completer<void>();
            final finishApply = Completer<void>();
            platform.beforeApply = () {
              applyStarted.complete();
              return finishApply.future;
            };
            final inFlight = changingSettings
                ? controller.setTime(hour: 20, minute: 45)
                : controller.reconcile(
                    ownerId: 'user-1',
                    dueCount: 3,
                    lastReviewedAt: null,
                    reviewActivityKnown: true,
                    force: true,
                  );
            await applyStarted.future;
            final queuedCancellation = controller.reconcile(
              ownerId: 'user-1',
              dueCount: 0,
              lastReviewedAt: null,
              reviewActivityKnown: true,
              force: true,
            );
            final queuedApply = controller.reconcile(
              ownerId: 'user-1',
              dueCount: 7,
              lastReviewedAt: null,
              reviewActivityKnown: true,
              force: true,
            );
            final operationsAtDisposal = platform.operationCount;

            controller.dispose();
            expect(controller.dispose, returnsNormally);
            expect(midnightTimer.isActive, isFalse);
            // The in-flight apply keeps its own deadline while disposal stops
            // the midnight timer and discards queued reconciliation.
            expect(timers.where((timer) => timer.isActive), hasLength(1));
            finishApply.complete();
            await Future.wait([inFlight, queuedCancellation, queuedApply]);

            expect(platform.operationCount, operationsAtDisposal);
            expect(timers.where((timer) => timer.isActive), isEmpty);
            if (changingSettings) {
              // A successful apply still finishes its existing save contract.
              expect(controller.value.hour, 20);
              expect(controller.value.minute, 45);
              final prefs = await SharedPreferences.getInstance();
              expect(prefs.getInt('recall_study_reminder_hour:user-1'), 20);
              expect(prefs.getInt('recall_study_reminder_minute:user-1'), 45);
            }

            await controller.reconcile(
              ownerId: 'user-1',
              dueCount: 9,
              lastReviewedAt: null,
              reviewActivityKnown: true,
              force: true,
            );
            for (final day in [26, 27]) {
              final next = DateTime(2026, 10, day, 0, 0, 0, 1);
              final elapsed = next.difference(now);
              now = next;
              await tester.pump(elapsed);
              expect(platform.operationCount, operationsAtDisposal);
              expect(timers.where((timer) => timer.isActive), isEmpty);
            }
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              final timer = parent.createTimer(zone, duration, callback);
              timers.add(timer);
              return timer;
            },
          ),
        );
      },
    );
  }
}
