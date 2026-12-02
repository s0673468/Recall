import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/decks_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/review_heatmap.dart';

import 'support/recall_test_harness.dart';

// Display-only polish from the 2026-12-01 picky pass: Undo says when a rating
// is already saved, Decks and Study show one set of counts, empty accounts get
// no dead buttons, decks group by subject and the heatmap is easy to tap.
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

  testWidgets('a sent rating shows a saved mark that explains itself', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final controller = await controllerFor(
      FakeRecallApi([testCard(id: 1), testCard(id: 2)]),
    );
    await tester.pumpWidget(host(StudyScreen(controller: controller)));
    final savedMark = find.byKey(const Key('recall_study_undo_saved'));
    // Nothing rated yet: the ordinary (inactive) Undo arrow.
    expect(savedMark, findsNothing);
    expect(find.byTooltip('Undo'), findsOneWidget);

    controller.flip();
    await controller.rate(Rating.good);
    await controller.syncPending();
    await tester.pumpAndSettle();

    expect(savedMark, findsOneWidget);
    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('recall_study_undo')))
          .onPressed,
      isNull,
    );
    final mark = tester.getSize(find.byKey(const Key('recall_study_undo')));
    expect(mark.shortestSide, greaterThanOrEqualTo(48));
    await tester.tap(savedMark);
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      find.text(
        'Saved to your account. Undo only works before a rating is sent.',
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the automatic review card reads the Study queue counts', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final due = DateTime.now().subtract(const Duration(days: 1));
    final api =
        FakeRecallApi([
            testCard(id: 1, state: 2, reps: 3, due: due, stability: 4),
            testCard(id: 2, state: 2, reps: 3, due: due, stability: 4),
            testCard(id: 3),
          ])
          // The server count includes every unseen card, far above the limit.
          ..deckCounts = const {1: (due: 2, neu: 300)};
    final controller = await controllerFor(api);
    expect(controller.state.dueRemaining, 2);
    expect(controller.state.newRemaining, 1);
    await tester.pumpWidget(
      host(DecksScreen(controller: controller, api: api, onStudyDeck: (_) {})),
    );
    await tester.pumpAndSettle();
    expect(find.text('Your core decks · 2 due · 1 new'), findsOneWidget);
  });

  testWidgets('without a live session new counts never pass the daily limit', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final api = FakeRecallApi(const [])
      ..deckCounts = const {1: (due: 7, neu: 300)};
    final controller = await controllerFor(api);
    await tester.pumpWidget(
      host(DecksScreen(controller: controller, api: api, onStudyDeck: (_) {})),
    );
    await tester.pumpAndSettle();
    expect(find.text('Your core decks · 7 due · 20 new'), findsOneWidget);
    expect(find.text('300 new'), findsNothing);
    expect(find.text('20 new'), findsOneWidget);
  });

  testWidgets('an empty account offers no dead Keep going or Start review', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final api = FakeRecallApi(const [], decks: const []);
    final controller = await controllerFor(api);
    await tester.pumpWidget(host(StudyScreen(controller: controller)));
    await tester.pumpAndSettle();
    expect(find.text('All caught up'), findsOneWidget);
    expect(find.textContaining('No cards yet.'), findsOneWidget);
    expect(find.text('Keep going'), findsNothing);
    expect(find.text('Reload'), findsOneWidget);

    final started = <int?>[];
    await tester.pumpWidget(
      host(
        DecksScreen(controller: controller, api: api, onStudyDeck: started.add),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Your core decks · 0 due · 0 new'), findsOneWidget);
    final button = find.widgetWithText(
      FilledButton,
      'Nothing to review right now',
    );
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.tap(find.byKey(const Key('recall_deck_hero')));
    expect(started, isEmpty);
    expect(find.byKey(const ValueKey('recall_decks_empty')), findsOneWidget);
  });

  testWidgets('core decks group by subject in natural order', (tester) async {
    SharedPreferences.setMockInitialValues({});
    phone(tester);
    final api =
        FakeRecallApi(
            [testCard()],
            decks: const [
              DeckRow(deckId: 1, name: 'ML::Module 10'),
              DeckRow(deckId: 2, name: 'Math::Module 1'),
              DeckRow(deckId: 3, name: 'ML::Module 2'),
              DeckRow(deckId: 4, name: 'Math::Module 2'),
            ],
          )
          ..deckCounts = const {
            1: (due: 1, neu: 0),
            2: (due: 2, neu: 0),
            3: (due: 3, neu: 0),
            4: (due: 4, neu: 0),
          };
    final controller = await controllerFor(api);
    final opened = <int?>[];
    await tester.pumpWidget(
      host(
        DecksScreen(controller: controller, api: api, onStudyDeck: opened.add),
      ),
    );
    await tester.pumpAndSettle();
    double top(Finder finder) => tester.getTopLeft(finder).dy;
    final math = find.byKey(const ValueKey('recall_deck_subject_Math'));
    final ml = find.byKey(const ValueKey('recall_deck_subject_ML'));
    final rows = [
      for (final name in [
        'Math  ›  Module 1',
        'Math  ›  Module 2',
        'ML  ›  Module 2',
        'ML  ›  Module 10',
      ])
        find.byKey(ValueKey('recall_deck_row_$name')),
    ];
    expect(top(math), lessThan(top(rows[0])));
    expect(top(rows[0]), lessThan(top(rows[1])));
    expect(top(rows[1]), lessThan(top(ml)));
    expect(top(ml), lessThan(top(rows[2])));
    expect(top(rows[2]), lessThan(top(rows[3])));
    await tester.tap(rows[3]);
    expect(opened, [1]);
  });

  testWidgets('a heatmap tap between squares and the day arrows pick days', (
    tester,
  ) async {
    phone(tester);
    final start = DateTime(2026, 6, 7);
    final days = [
      for (var i = 0; i < 26 * 7; i++)
        HeatmapDay(
          date: DateTime(start.year, start.month, start.day + i),
          count: i,
          level: i == 0 ? 0 : 1 + i % 4,
        ),
    ];
    await tester.pumpWidget(
      host(SingleChildScrollView(child: ReviewHeatmap(days: days))),
    );
    final grid = tester.getRect(find.byKey(const Key('heatmap_grid')));
    // The right edge of the last column (gap included) picks a last-week day.
    await tester.tapAt(Offset(grid.right - 1, grid.bottom - 1));
    await tester.pump();
    expect(find.textContaining('· ${days.last.count} reviews'), findsOneWidget);

    final previous = find.byKey(const Key('heatmap_previous_day'));
    expect(tester.getSize(previous).shortestSide, greaterThanOrEqualTo(48));
    await tester.tap(previous);
    await tester.pump();
    expect(
      find.textContaining('· ${days[days.length - 2].count} reviews'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('heatmap_next_day')));
    await tester.pump();
    expect(find.textContaining('· ${days.last.count} reviews'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
