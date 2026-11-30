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

  test('replacement setup runs while Android owner clear is pending', () async {
    final ownerSent = Completer<void>();
    final ownerSaved = Completer<void>();
    final now = DateTime.utc(2026, 10, 23, 18);
    final controller = StudyReminderController(
      platform: platform,
      clock: () => now,
    );
    addTearDown(controller.dispose);
    await controller.activateOwner('synthetic-owner');
    final previousOwner = calls.first.arguments;
    await controller.reconcile(
      ownerId: 'synthetic-owner',
      dueCount: 0,
      dueCountUpdatedAt: now,
      lastReviewedAt: null,
      reviewActivityKnown: true,
    );
    final oldCandidate = calls.last.arguments;
    expect(controller.canDeliverCount('synthetic-owner', oldCandidate), isTrue);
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
      controller.recordOwner('synthetic-b').ignore();
      setupStarted = true;
      throw StateError('sample account preference setup failure');
    }

    final result = expectLater(signInWithFailedSetup(), throwsStateError);
    await ownerSent.future;
    await result;
    expect(setupStarted, isTrue);
    expect(calls.single.arguments, isNot(previousOwner));
    expect(
      controller.canDeliverCount('synthetic-owner', oldCandidate),
      isFalse,
    );
    expect(controller.canDeliverCount('synthetic-b', oldCandidate), isFalse);
    ownerSaved.complete();
    expect(controller.value.enabled, isFalse);
    expect(calls.map((call) => call.method), ['setOwner']);
  });

  test(
    'Android delivery uses live owner, snapshot and freshness proof',
    () async {
      var now = DateTime.utc(2026, 10, 23, 18);
      const owner = 'synthetic-owner';
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      MethodChannelStudyReminderPlatform.setDeliveryVerifier(
        (candidate) => reminder.canDeliverCount(owner, candidate),
      );
      addTearDown(
        () => MethodChannelStudyReminderPlatform.setDeliveryVerifier(null),
      );

      await reminder.activateOwner(owner);
      await reminder.reconcile(
        ownerId: owner,
        dueCount: 12,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      final candidate = calls.last.arguments as Map;
      Future<Object?> ask(Object? value) async {
        final reply = await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('verifyDelivery', value)),
          null,
        );
        return channel.codec.decodeEnvelope(reply!);
      }

      expect(await ask(candidate), isTrue);
      expect(await ask({...candidate, 'dueCount': 0}), isFalse);
      expect(
        await ask({...candidate, 'ownerKey': 'different-session'}),
        isFalse,
      );
      now = DateTime.utc(2026, 10, 24, 3);
      expect(await ask(candidate), isFalse);
    },
  );

  test('sign-out cancels the alarm even if clearing its owner hangs', () async {
    final hungClear = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'setOwner' && call.arguments == null) {
        await hungClear.future;
      }
      return null;
    });
    final reminder = StudyReminderController(
      platform: platform,
      nativeTimeout: const Duration(milliseconds: 30),
    );
    addTearDown(reminder.dispose);
    addTearDown(hungClear.complete);
    await reminder.activateOwner('synthetic-owner');
    calls.clear();
    await expectLater(
      reminder.releaseOwner(),
      throwsA(isA<TimeoutException>()),
    );
    expect(calls.map((call) => call.method), ['setOwner', 'cancel']);
    expect(hungClear.isCompleted, isFalse);
    await reminder.activateOwner('synthetic-owner');
    expect(calls.last.method, 'apply');

    calls.clear();
    final staleSignOut = reminder.releaseOwner();
    await reminder.activateOwner('synthetic-owner');
    await staleSignOut;
    expect(calls.where((call) => call.method == 'cancel'), isEmpty);
  });

  test(
    'Android cancel has a deadline and does not park reminder setup',
    () async {
      final hungCancel = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'cancel') await hungCancel.future;
        return null;
      });
      final reminder = StudyReminderController(
        platform: platform,
        nativeTimeout: const Duration(milliseconds: 25),
      );
      addTearDown(reminder.dispose);
      addTearDown(hungCancel.complete);
      await reminder.activateOwner('synthetic-owner');
      await expectLater(
        reminder.releaseOwner(),
        throwsA(isA<TimeoutException>()),
      );
      expect(hungCancel.isCompleted, isFalse);
      await reminder.activateOwner('synthetic-owner');
      expect(reminder.value.enabled, isTrue);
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
