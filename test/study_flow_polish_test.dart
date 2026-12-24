import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<({ReviewController controller, FakeRecallApi api})> pumpStudy(
    WidgetTester tester, {
    int cards = 2,
    bool readingInput = false,
    double scale = 1,
    Size size = const Size(800, 700),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api =
        FakeRecallApi([
            for (var id = 1; id <= cards; id++)
              testCard(id: id, front: 'Synthetic question $id'),
          ])
          ..failApplyReview = true
          ..failApplyFlag = true;
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      clock: () => DateTime.utc(2026, 10, 24, 12),
    );
    addTearDown(controller.dispose);
    await controller.load();
    // Keep ratings unsent so their durable local count and Undo can be checked.
    api.beforeQueue = () async => throw StateError('Synthetic offline fetch');
    await controller.refresh();
    final study = StudyScreen(controller: controller, nativeIos: false);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHouseTheme(),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(scale),
          ),
          child: Scaffold(
            body: readingInput
                ? Row(
                    children: [
                      Expanded(child: study),
                      const Expanded(child: TextField()),
                    ],
                  )
                : study,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (controller: controller, api: api);
  }

  testWidgets('Space reveals then rates Good without revealing the next card', (
    tester,
  ) async {
    final (:controller, :api) = await pumpStudy(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(controller.state.showBack, isTrue);
    expect(await controller.store.outbox(), isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    final pending = await controller.store.outbox();
    expect(pending, hasLength(1));
    expect(pending.single['rating'], Rating.good.value);
    expect(pending.single['card_id'], 1);
    expect(controller.state.current?.id, 2);
    expect(controller.state.showBack, isFalse);
    expect(studyCount, findsNothing);
    expect(api.applied, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a screen reader finds Show answer where it stands', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpStudy(tester);
    final node = tester.getSemantics(find.bySemanticsLabel('Show answer'));
    // Its own button, not the whole page around it.
    expect(node.rect.height, HsMainButton.height);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('held Space is consumed without rating or scrolling', (
    tester,
  ) async {
    final (:controller, api: _) = await pumpStudy(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(controller.state.showBack, isTrue);
    expect(await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space), isTrue);
    await tester.pumpAndSettle();
    expect(await controller.store.outbox(), isEmpty);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pumpWidget(const SizedBox());
  });

  for (final modifier in [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.shiftLeft,
  ]) {
    testWidgets('${modifier.keyLabel} combinations leave study unchanged', (
      tester,
    ) async {
      final (:controller, api: _) = await pumpStudy(tester);
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(controller.state.showBack, isFalse);
      controller.flip();
      await tester.pumpAndSettle();
      for (final key in [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      expect(await controller.store.outbox(), isEmpty);
      expect(controller.state.current?.id, 1);
      await tester.sendKeyUpEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
      await tester.pumpAndSettle();
      expect(
        (await controller.store.outbox()).single['rating'],
        Rating.good.value,
      );
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Space activates the focused line of a sheet, never the card', (
    tester,
  ) async {
    final (:controller, api: _) = await pumpStudy(tester);
    controller.flip();
    await tester.pumpAndSettle();
    // Only keys: Tab reaches "…", Space opens it, Tab reaches its first line.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(sheetLine('Like this card'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(sheetLine('Hide it until Sunday'), findsNothing);
    expect(controller.currentLiked, isTrue);
    expect(find.text('Liked · keep this style'), findsOneWidget);
    expect(controller.state.current?.id, 1);
    expect(await controller.store.outbox(), isEmpty);
    // The keys are back on "…", where they were.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(sheetLine('You like this card'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(controller.currentLiked, isFalse);
    expect(find.text('Like removed'), findsOneWidget);
    expect(controller.state.reviewedToday, 0);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a click in the sheet Space goes on with the card', (
    tester,
  ) async {
    final (:controller, api: _) = await pumpStudy(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    await tester.tap(await findInStudyMenu(tester, 'Like this card'));
    await tester.pumpAndSettle();
    expect(controller.currentLiked, isTrue);
    expect(await controller.store.outbox(), isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    final pending = await controller.store.outbox();
    expect(pending.single['card_id'], 1);
    expect(pending.single['rating'], Rating.good.value);
    expect(controller.state.current?.id, 2);
    expect(controller.state.showBack, isFalse);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'reading input keeps its keys and clicking Study restores Space',
    (tester) async {
      final (:controller, api: _) = await pumpStudy(tester, readingInput: true);
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '1234');
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
      await tester.pumpAndSettle();
      expect(controller.state.showBack, isFalse);
      expect(await controller.store.outbox(), isEmpty);
      await tester.tap(find.text('Synthetic question 1'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(controller.state.showBack, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(controller.state.current?.id, 2);
      expect(controller.state.reviewedToday, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'completion keeps last dislike feedback without daily count at ${scale}x',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final (:controller, api: _) = await pumpStudy(
          tester,
          scale: scale,
          size: const Size(320, 740),
        );
        await tester.tap(find.text('Show answer'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Good'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Show answer'));
        await tester.pumpAndSettle();
        await tester.tap(await findInStudyMenu(tester, 'Hide it until Sunday'));
        // Not to the end of the day's drawing, which outlasts the message.
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(controller.state.isDone, isTrue);
        expect(controller.state.reviewedToday, 1);
        expect(studyCount, findsNothing);
        expect(find.text('Hidden until Sunday review'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp(r'\d')), findsNothing);
        expect(
          tester
              .getSemantics(find.text('Hidden until Sunday review'))
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.text('Hidden until Sunday review'), findsNothing);
        expect(studyCount, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        semantics.dispose();
      },
    );
  }

  testWidgets('last rating and Undo retain the durable daily total', (
    tester,
  ) async {
    final (:controller, api: _) = await pumpStudy(tester, cards: 1);
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Good'));
    await tester.pumpAndSettle();
    expect(controller.state.isDone, isTrue);
    expect(studyCount, findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(controller.state.current?.id, 1);
    expect(controller.state.showBack, isFalse);
    expect(studyCount, findsNothing);
    expect(await controller.store.outbox(), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
