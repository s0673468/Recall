import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';

import 'support/recall_test_harness.dart';

// Display-only honesty on the Study page: Undo shows only while it works, and
// an empty account gets no dead buttons.
void main() {
  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<ReviewController> controllerFor(FakeRecallApi api) async {
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
    );
    addTearDown(controller.dispose);
    await controller.load();
    return controller;
  }

  Widget host(Widget child) => MaterialApp(
    theme: buildHouseTheme(),
    home: Scaffold(body: child),
  );

  testWidgets('Undo is on the page exactly while a rating can be taken back', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final api = FakeRecallApi([testCard(id: 1), testCard(id: 2)]);
    final controller = await controllerFor(api);
    await tester.pumpWidget(host(StudyScreen(controller: controller)));
    final undo = find.text('Undo', skipOffstage: false);
    // Nothing rated yet, so there is nothing to take back.
    expect(undo, findsNothing);

    // Once a rating is on its way the page offers nothing it cannot do.
    final sent = Completer<void>();
    api.beforeApplyReview = () => sent.future;
    controller.flip();
    await controller.rate(Rating.good);
    await tester.pumpAndSettle();
    expect(controller.canUndo, isFalse);
    expect(undo, findsNothing);
    sent.complete();
    await controller.syncPending();
    await tester.pumpAndSettle();
    expect(api.applied, hasLength(1));
    expect(undo, findsNothing);
    // And it does not talk about saving or sending.
    expect(
      find.textContaining(RegExp('sav|sync|sent', caseSensitive: false)),
      findsNothing,
    );

    // Offline the next one waits on the phone, and Undo is there for it.
    api.beforeApplyReview = () async => throw StateError('offline');
    api.beforeQueue = () async => throw StateError('offline');
    await controller.refresh();
    controller.flip();
    await controller.rate(Rating.good);
    await tester.pumpAndSettle();
    expect(undo, findsOneWidget);
    expect(
      tester
          .getSize(find.ancestor(of: undo, matching: find.byType(TextButton)))
          .shortestSide,
      greaterThanOrEqualTo(48),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty account offers Refresh and no dead Keep going', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final api = FakeRecallApi(const [], decks: const []);
    final controller = await controllerFor(api);
    await tester.pumpWidget(host(StudyScreen(controller: controller)));
    await tester.pumpAndSettle();
    expect(find.text('No cards yet.'), findsOneWidget);
    expect(find.text('Keep going'), findsNothing);

    // Refresh is a live way out: it asks for the cards again.
    var asked = 0;
    api.beforeQueue = () async => asked++;
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(asked, greaterThan(0));
    expect(find.text('No cards yet.'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });
}
