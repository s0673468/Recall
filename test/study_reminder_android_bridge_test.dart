import 'dart:async';

// Synthetic owner/settings and a mocked Android method channel only.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.german.ankiReview/studyReminder');
  const platform = MethodChannelStudyReminderPlatform();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({
      'recall_study_reminder_enabled:synthetic-owner': true,
    });
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final permission in <bool?>[true, false, null]) {
    test(
      'Android permission response $permission is interpreted safely',
      () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return permission;
        });
        expect(await platform.requestPermission(), permission == true);
        expect(calls.single.method, 'requestPermission');
        expect(calls.single.arguments, isNull);
      },
    );
  }

  test(
    'Android receives the exact eligibility and local reminder time',
    () async {
      final updatedAt = DateTime.utc(2026, 10, 23, 18);
      const ownerKey = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      await platform.setOwner(ownerKey);
      await platform.apply(
        const StudyReminderSettings(enabled: true, hour: 23, minute: 59),
        dueCount: 7,
        studiedToday: false,
        dueCountUpdatedAt: updatedAt,
        ownerKey: ownerKey,
      );
      await platform.apply(
        const StudyReminderSettings(enabled: false, hour: 0, minute: 0),
        dueCount: null,
        studiedToday: true,
      );
      expect(calls.map((call) => call.method), ['setOwner', 'apply', 'apply']);
      expect(calls.map((call) => call.arguments), [
        ownerKey,
        {
          'enabled': true,
          'hour': 23,
          'minute': 59,
          'dueCount': 7,
          'studiedToday': false,
          'ownerKey': ownerKey,
          'dueCountUpdatedAt': updatedAt.millisecondsSinceEpoch,
        },
        {
          'enabled': false,
          'hour': 0,
          'minute': 0,
          'dueCount': null,
          'studiedToday': true,
          'ownerKey': null,
        },
      ]);
    },
  );

  test(
    'Android settings recovery and cancellation use their native methods',
    () async {
      await platform.openNotificationSettings();
      await platform.cancel();
      expect(calls.map((call) => call.method), ['openSettings', 'cancel']);
      expect(calls.map((call) => call.arguments), [null, null]);
    },
  );

  test('native failures remain visible to reminder retry logic', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(code: 'synthetic_native_failure');
    });
    for (final operation in <Future<void> Function()>[
      () async {
        await platform.requestPermission();
      },
      platform.openNotificationSettings,
      () => platform.setOwner(null),
      () => platform.apply(
        const StudyReminderSettings(enabled: true, hour: 19, minute: 0),
        dueCount: 7,
        studiedToday: false,
      ),
      platform.cancel,
    ]) {
      await expectLater(
        operation(),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'synthetic_native_failure',
          ),
        ),
      );
    }
    expect(calls.map((call) => call.method), [
      'requestPermission',
      'openSettings',
      'setOwner',
      'apply',
      'cancel',
    ]);
  });

  test(
    'cancelPending preserves the preference and permits identical reapply',
    () async {
      final now = DateTime(2026, 10, 23, 12);
      final controller = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(controller.dispose);
      await controller.initialize(ownerId: 'synthetic-owner');
      await controller.reconcile(
        ownerId: 'synthetic-owner',
        dueCount: 7,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      calls.clear();

      await controller.cancelPending();
      await controller.reconcile(
        ownerId: 'synthetic-owner',
        dueCount: 7,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );

      expect(calls.map((call) => call.method), ['cancel', 'apply']);
      expect(controller.value.enabled, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool('recall_study_reminder_enabled:synthetic-owner'),
        isTrue,
      );
    },
  );

  test(
    'a failed native apply permits retry of identical eligibility',
    () async {
      final now = DateTime(2026, 10, 23, 12);
      final controller = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(controller.dispose);
      var failApply = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'apply' && failApply) {
          throw PlatformException(code: 'synthetic_native_failure');
        }
        return null;
      });
      await controller.initialize(ownerId: 'synthetic-owner');
      calls.clear();
      failApply = true;
      Future<void> reconcile() => controller.reconcile(
        ownerId: 'synthetic-owner',
        dueCount: 7,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );

      await expectLater(reconcile(), throwsA(isA<PlatformException>()));
      failApply = false;
      await reconcile();

      expect(calls.map((call) => call.method), ['apply', 'apply']);
      expect(calls[0].arguments, calls[1].arguments);
      expect(controller.value.enabled, isTrue);
    },
  );

  for (final aCount in [0, 12]) {
    test(
      'owner changes before failed B preference setup (A count: $aCount)',
      () async {
        final now = DateTime.utc(2026, 10, 23, 18);
        final bPrefsStarted = Completer<void>();
        final bPrefs = Completer<SharedPreferences>();
        var loadB = false;
        final controller = StudyReminderController(
          platform: platform,
          clock: () => now,
          prefsLoader: () {
            if (!loadB) return SharedPreferences.getInstance();
            // When B's own preference lookup starts, Android has already been
            // told to replace the owner and invalidate any scheduled count.
            expect(calls.single.method, 'setOwner');
            bPrefsStarted.complete();
            return bPrefs.future;
          },
        );
        addTearDown(controller.dispose);
        const a = 'synthetic-owner';
        const b = 'synthetic-b';
        await controller.activateOwner(a);
        final aKey = calls.first.arguments;
        await controller.reconcile(
          ownerId: a,
          dueCount: aCount,
          dueCountUpdatedAt: now,
          lastReviewedAt: null,
          reviewActivityKnown: true,
        );
        expect((calls.last.arguments as Map)['dueCount'], aCount);
        expect((calls.last.arguments as Map)['ownerKey'], aKey);
        calls.clear();

        loadB = true;
        final switchResult = expectLater(
          controller.activateOwner(b),
          throwsStateError,
        );
        await bPrefsStarted.future;
        expect(calls.single.arguments, isNot(aKey));
        expect(calls.single.arguments, matches(RegExp(r'^[0-9a-f]{32}$')));
        bPrefs.completeError(StateError('sample preference failure'));
        await switchResult;
        for (final owner in [a, b]) {
          await controller.reconcile(
            ownerId: owner,
            dueCount: 4,
            dueCountUpdatedAt: now,
            lastReviewedAt: null,
            reviewActivityKnown: true,
          );
        }
        expect(calls.map((call) => call.method), ['setOwner']);
        expect(controller.value.enabled, isFalse);
      },
    );
  }

  test(
    'account setup waits for Android to record the replacement owner',
    () async {
      final ownerSent = Completer<void>();
      final ownerSaved = Completer<void>();
      final controller = StudyReminderController(platform: platform);
      addTearDown(controller.dispose);
      await controller.activateOwner('synthetic-owner');
      final previousOwner = calls.first.arguments;
      calls.clear();

      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'setOwner') {
          ownerSent.complete();
          await ownerSaved.future;
        }
        return null;
      });

      var setupStarted = false;
      Future<void> signInWithFailedSetup() async {
        await controller.recordOwner('synthetic-b');
        setupStarted = true;
        throw StateError('sample account preference setup failure');
      }

      final result = expectLater(signInWithFailedSetup(), throwsStateError);
      await ownerSent.future;
      expect(setupStarted, isFalse);
      expect(calls.single.arguments, isNot(previousOwner));
      ownerSaved.complete();
      await result;
      expect(setupStarted, isTrue);
      expect(controller.value.enabled, isFalse);
      expect(calls.map((call) => call.method), ['setOwner']);
    },
  );

  testWidgets(
    'midnight reevaluates yesterday study without a foreground event',
    (tester) async {
      var now = DateTime.utc(2027, 1, 1, 2, 59, 59);
      final controller = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      try {
        await controller.initialize(ownerId: 'synthetic-owner');
        await controller.reconcile(
          ownerId: 'synthetic-owner',
          dueCount: 7,
          dueCountUpdatedAt: now,
          lastReviewedAt: now,
          reviewActivityKnown: true,
        );
        expect(calls.last.method, 'apply');
        final ownerKey = calls.first.arguments;
        expect((calls.last.arguments as Map)['studiedToday'], isTrue);
        calls.clear();

        now = DateTime.utc(2027, 1, 1, 3);
        await tester.pump(const Duration(seconds: 1, milliseconds: 1));
        await tester.pump();

        expect(calls.single.method, 'apply');
        expect(calls.single.arguments, {
          'enabled': true,
          'hour': 19,
          'minute': 0,
          'dueCount': null,
          'studiedToday': false,
          'ownerKey': ownerKey,
        });
        // Signing out must cancel the timer rearmed for the following midnight.
        await controller.releaseOwner();
        now = DateTime.utc(2027, 1, 2, 3);
        await tester.pump(const Duration(days: 1));
        expect(calls.map((call) => call.method), [
          'apply',
          'setOwner',
          'cancel',
        ]);
      } finally {
        controller.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
