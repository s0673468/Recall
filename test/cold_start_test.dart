import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/app/recall_app.dart';
import 'package:health_anki_flutter/app/recall_dependencies.dart';
import 'package:health_anki_flutter/core/background/background_sync_coordinator.dart';
import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';

import 'support/recall_test_harness.dart';

class _NoBackground implements BackgroundSyncPlatform {
  @override
  Future<void> start(Future<String> Function() onSyncRequested) async {}
}

/// The whole start of the app, from `main` to the first page he can use.
void main() {
  late Completer<bool> screenLeft;

  Future<void> start(
    WidgetTester tester, {
    bool fromIcon = true,
    Duration takes = Duration.zero,
  }) async {
    SharedPreferences.setMockInitialValues({});
    HouseOpening.resetForTest();
    screenLeft = Completer();
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final (name, answer) in [
      ('com.llfbandit.app_links/messages', (MethodCall _) async => null),
      ('com.llfbandit.app_links/events', (MethodCall _) async => null),
      (
        'house.style/launch',
        (MethodCall call) async =>
            call.method == 'fromIcon' ? fromIcon : await screenLeft.future,
      ),
    ]) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(channel, answer);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final api = FakeRecallApi([]);
    final prefs = RecallPrefsController(api: api);
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      prefs: prefs,
    );
    await controller.load();
    runRecall(() async {
      await Future<void>.delayed(takes);
      return RecallDependencies(
        api: api,
        reviewController: controller,
        recallPrefs: prefs,
        studyReminder: StudyReminderController(),
        backgroundSync: BackgroundSyncCoordinator(
          platform: _NoBackground(),
          sync: controller.syncPendingInBackground,
        ),
      );
    });
    await tester.pump(takes);
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
    expect(find.byType(HouseOpening), findsOneWidget);
  }

  /// The letter on top of the page, there for as long as the opening lasts.
  final letter = find.byWidgetPredicate(
    (widget) =>
        widget is CustomPaint &&
        widget.painter.runtimeType.toString() == '_OpeningPainter',
  );
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('the icon’s letter waits for the phone, then becomes the name', (
    tester,
  ) async {
    await start(tester);
    await tester.pump(const Duration(milliseconds: 800));
    expect(letter, findsOneWidget);

    screenLeft.complete(true);
    await tester.pump();
    await tester.pump();
    await tester.pump(HsMotion.opening ~/ 2);
    expect(letter, findsOneWidget, reason: 'The wait took none of it.');
    await tester.pump(HsMotion.opening);
    await tester.pump();
    expect(letter, findsNothing);
  }, variant: android);

  testWidgets('a reminder or the widget goes straight to the page', (
    tester,
  ) async {
    await start(tester, fromIcon: false);
    expect(letter, findsNothing);
    screenLeft.complete(true);
  }, variant: android);

  testWidgets('a slow start does not bring the letter back', (tester) async {
    await start(tester, takes: const Duration(seconds: 4));
    expect(letter, findsNothing);
    screenLeft.complete(true);
  }, variant: android);
}
