import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/core/widgets/frame/app_frame.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/catch_up_state.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

// Keep the real controller, store and (in Chrome) origin-wide Web Locks.
// Browser promise callbacks need the real event loop: pumpAndSettle alone only
// drains Flutter's fake clock and can leave storage-dependent actions parked.
Future<void> _act(
  WidgetTester tester,
  ReviewController controller,
  Future<void> Function() action,
) async {
  await tester.runAsync(() async {
    await action();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    // A choice in a sheet starts its action a moment after the tap.
    do {
      if (DateTime.now().isAfter(deadline)) {
        fail('Study action did not finish within five seconds');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    } while (controller.rateInFlight ||
        controller.likeInFlight ||
        controller.undoInFlight);
  });
  await tester.pumpAndSettle();
}

/// Chooses [lines] one after another, starting at "…". The first tap already
/// runs on the real event loop, because whatever a sheet starts stays there.
Future<void> _choose(
  WidgetTester tester,
  ReviewController controller,
  List<String> lines,
) async {
  await tester.runAsync(() => tester.tap(find.byTooltip('More options')));
  await tester.pumpAndSettle();
  for (final line in lines) {
    await tester.ensureVisible(sheetLine(line));
    await tester.pumpAndSettle();
    await _act(tester, controller, () => tester.tap(sheetLine(line)));
  }
}

Future<({ReviewController controller, FakeRecallApi api})> _pumpStudy(
  WidgetTester tester, {
  int cards = 2,
  ValueNotifier<int>? tab,
  bool catchUp = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(800, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final now = DateTime.utc(2026, 10, 24, 12);
  final api = FakeRecallApi([
    for (var id = 1; id <= cards; id++)
      testCard(id: id, state: 2, due: now.subtract(const Duration(days: 1))),
  ])..failApplyFlag = true;
  final store = LocalReviewStore();
  final controller = ReviewController(
    api: api,
    engine: FsrsEngine(),
    store: store,
    clock: () => now,
  );
  addTearDown(controller.dispose);
  await tester.runAsync(() async {
    if (catchUp) {
      await store.saveCatchUpState(
        const CatchUpLocalState(
          mode: CatchUpMode.active,
          dayKey: '2026-10-24',
          completedToday: 19,
        ),
      );
    }
    await controller.load();
    // Preserve never-sent ratings for exact durable rating/Undo assertions.
    api.beforeQueue = () async => throw StateError('Synthetic offline fetch');
    await controller.refresh();
  });
  final study = StudyScreen(controller: controller, nativeIos: false);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildHouseTheme(),
      home: Scaffold(
        body: tab == null
            ? study
            : ValueListenableBuilder<int>(
                valueListenable: tab,
                child: study,
                builder: (context, index, child) => AppPlace(
                  index: index,
                  child: ExcludeFocus(
                    excluding: index != 0,
                    child: Offstage(offstage: index != 0, child: child),
                  ),
                ),
              ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(controller.state.offline, isTrue);
  expect(find.text('Show answer'), findsOneWidget);
  return (controller: controller, api: api);
}

void main() {
  group('fixture study acceptance', () {
    testWidgets('Space reveals, second Space saves exactly one Good', (
      tester,
    ) async {
      final (:controller, :api) = await _pumpStudy(tester);
      await _act(
        tester,
        controller,
        () => tester.sendKeyEvent(LogicalKeyboardKey.space),
      );
      expect(controller.state.showBack, isTrue);
      expect(find.text('Good'), findsOneWidget);
      expect(await tester.runAsync(controller.store.outbox), isEmpty);

      await _act(
        tester,
        controller,
        () => tester.sendKeyEvent(LogicalKeyboardKey.space),
      );
      final pending = (await tester.runAsync(controller.store.outbox))!;
      expect(pending, hasLength(1));
      expect(pending.single['rating'], Rating.good.value);
      expect(pending.single['card_id'], 1);
      expect(controller.state.current?.id, 2);
      expect(controller.state.showBack, isFalse);
      expect(find.text('Show answer'), findsOneWidget);
      expect(studyCount, findsNothing);
      expect(api.applied, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'changing tabs forgets a prepared question and restores the keys',
      (tester) async {
        final tab = ValueNotifier(0);
        addTearDown(tab.dispose);
        final (:controller, api: _) = await _pumpStudy(tester, tab: tab);
        Future<void> space() => _act(
          tester,
          controller,
          () => tester.sendKeyEvent(LogicalKeyboardKey.space),
        );
        await space();
        await tester.pump(const Duration(seconds: 1));
        const key = ValueKey('study_card_2');
        final staged = find.byKey(key, skipOffstage: false);
        expect(staged, findsOneWidget);
        expect(find.byKey(key), findsNothing);
        tab.value = 1;
        await tester.pumpAndSettle();
        expect(staged, findsNothing);
        await space();
        await tester.pump(const Duration(seconds: 1));
        expect(await tester.runAsync(controller.store.outbox), isEmpty);
        expect(staged, findsNothing);
        tab.value = 0;
        await tester.pumpAndSettle();
        expect(find.text('Good'), findsOneWidget);
        await space();
        final pending = (await tester.runAsync(controller.store.outbox))!;
        expect(pending, hasLength(1));
        expect(pending.single['card_id'], 1);
        expect(pending.single['rating'], Rating.good.value);
        expect(find.byKey(key), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    final ratings = {
      LogicalKeyboardKey.digit1: Rating.again,
      LogicalKeyboardKey.digit2: Rating.hard,
      LogicalKeyboardKey.digit3: Rating.good,
      LogicalKeyboardKey.digit4: Rating.easy,
    };
    for (final entry in ratings.entries) {
      testWidgets(
        '${entry.key.keyLabel} saves ${entry.value.name} only after reveal',
        (tester) async {
          final (:controller, api: _) = await _pumpStudy(tester);
          await _act(tester, controller, () => tester.sendKeyEvent(entry.key));
          expect(controller.state.current?.id, 1);
          expect(await tester.runAsync(controller.store.outbox), isEmpty);
          await _act(
            tester,
            controller,
            () => tester.sendKeyEvent(LogicalKeyboardKey.space),
          );
          await _act(tester, controller, () => tester.sendKeyEvent(entry.key));
          final pending = (await tester.runAsync(controller.store.outbox))!;
          expect(pending, hasLength(1));
          expect(pending.single['rating'], entry.value.value);
          expect(pending.single['card_id'], 1);
          expect(controller.state.current?.id, 2);
          expect(controller.state.showBack, isFalse);
          expect(studyCount, findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets(
      'Like toggles; dislike hides and Undo restores without a rating',
      (tester) async {
        final (:controller, api: _) = await _pumpStudy(tester);
        // Nothing to say about an answer he has not seen.
        await openStudyMenu(tester);
        expect(find.text('Something’s wrong with it'), findsOneWidget);
        expect(find.text('Like this card'), findsNothing);
        expect(find.text('Hide it until Sunday'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await _act(
          tester,
          controller,
          () => tester.tap(find.text('Show answer')),
        );
        await _choose(tester, controller, ['Like this card']);
        expect(controller.currentLiked, isTrue);
        expect(find.text('Liked · keep this style'), findsOneWidget);
        expect(
          (await tester.runAsync(
            controller.store.flagOutbox,
          ))!.single['reason'],
          'like',
        );
        await _choose(tester, controller, ['You like this card']);
        // Unlike withdraws its durable intent in the serialized background
        // flag flush; joining it avoids racing the acknowledgement assertion.
        await tester.runAsync(controller.syncPending);
        await tester.pumpAndSettle();
        expect(controller.currentLiked, isFalse);
        expect(find.text('Like removed'), findsOneWidget);
        expect(await tester.runAsync(controller.store.flagOutbox), isEmpty);

        await _choose(tester, controller, ['Hide it until Sunday']);
        expect(controller.state.current?.id, 2);
        expect(find.text('Hidden until Sunday review'), findsOneWidget);
        expect(
          (await tester.runAsync(
            controller.store.flagOutbox,
          ))!.single['reason'],
          'dislike',
        );
        await _act(tester, controller, () => tester.tap(find.text('Undo')));
        expect(controller.state.current?.id, 1);
        expect(controller.state.showBack, isFalse);
        expect(await tester.runAsync(controller.store.flagOutbox), isEmpty);
        expect(await tester.runAsync(controller.store.hiddenCardIds), isEmpty);
        expect(await tester.runAsync(controller.store.outbox), isEmpty);
        expect(studyCount, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    for (final catchUp in [false, true]) {
      for (final reason in ['dislike', 'delete']) {
        testWidgets('$reason of the last card offers Undo on the last page '
            '(catch-up: $catchUp)', (tester) async {
          final (:controller, api: _) = await _pumpStudy(
            tester,
            cards: 1,
            catchUp: catchUp,
          );
          if (reason == 'dislike') {
            await tester.tap(find.text('Show answer'));
            await tester.pumpAndSettle();
            await _choose(tester, controller, ['Hide it until Sunday']);
          } else {
            await _choose(tester, controller, [
              'Something’s wrong with it',
              'Delete it',
            ]);
          }
          expect(controller.state.isDone, isTrue);
          expect(
            find.text(catchUp ? 'Enough for today.' : 'Done for today.'),
            findsOneWidget,
          );
          expect(
            find.text(
              reason == 'delete'
                  ? 'Marked for deletion'
                  : 'Hidden until Sunday review',
            ),
            findsOneWidget,
          );
          expect(find.text('Undo'), findsOneWidget);
          // Undo stays for as long as it works, after the notice has gone.
          await tester.pump(const Duration(seconds: 4));
          await tester.pumpAndSettle();
          expect(find.text('Undo'), findsOneWidget);
          await _act(tester, controller, () => tester.tap(find.text('Undo')));
          expect(find.text('Undo'), findsNothing);
          expect(controller.state.current?.id, 1);
          expect(controller.state.showBack, isFalse);
          expect(find.text('Show answer'), findsOneWidget);
          expect(
            await tester.runAsync(controller.store.hiddenCardIds),
            isEmpty,
          );
          expect(await tester.runAsync(controller.store.flagOutbox), isEmpty);
          expect(studyCount, findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }

      testWidgets('Undo after a hide was undone takes back the rating '
          '(catch-up: $catchUp)', (tester) async {
        final (:controller, api: _) = await _pumpStudy(
          tester,
          cards: 1,
          catchUp: catchUp,
        );
        await _act(tester, controller, () => controller.hideCurrent('dislike'));
        await _act(tester, controller, controller.undo);
        await _act(
          tester,
          controller,
          () => tester.tap(find.text('Show answer')),
        );
        await _act(tester, controller, () => tester.tap(find.text('Good')));
        expect(
          (await tester.runAsync(controller.store.outbox))!.single['card_id'],
          1,
        );
        expect(find.text('Undo'), findsOneWidget);
        await _act(tester, controller, () => tester.tap(find.text('Undo')));
        expect(find.text('Undo'), findsNothing);
        expect(controller.state.current?.id, 1);
        expect(studyCount, findsNothing);
        expect(await tester.runAsync(controller.store.outbox), isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  });
}
