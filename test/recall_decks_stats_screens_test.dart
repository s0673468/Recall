import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/stats_service.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/decks_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/stats_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/memory_chart.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

// Invented decks, topics and reviews only.
final _now = DateTime.utc(2026, 12, 22, 21);

const _sizes = [
  (Size(390, 844), 1.0),
  (Size(320, 780), 2.0),
  (Size(720, 780), 1.3),
  (Size(1280, 720), 1.0),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ReviewController> show(
    WidgetTester tester,
    FakeRecallApi api,
    Widget Function(ReviewController controller) page, {
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    SharedPreferences.setMockInitialValues({});
    await loadStudyFonts();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
    );
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: child!,
        ),
        home: Scaffold(body: page(controller)),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  group('Choose a deck', () {
    const decks = [
      DeckRow(deckId: 1, name: 'Machine learning::Module 10 Attention'),
      DeckRow(deckId: 2, name: 'Machine learning::Module 2 Vectors'),
      DeckRow(deckId: 3, name: 'Computing'),
      DeckRow(deckId: 4, name: 'Opt-in::Portuguese'),
    ];
    Finder row(int id) => find.byKey(ValueKey('recall_deck_row_$id'));
    final automatic = find.byKey(const Key('recall_deck_row_automatic'));

    Future<List<int?>> open(
      WidgetTester tester,
      FakeRecallApi api, {
      Size size = const Size(390, 844),
      double scale = 1,
    }) async {
      final chosen = <int?>[];
      await show(
        tester,
        api,
        (controller) => DecksScreen(
          controller: controller,
          api: api,
          onStudyDeck: chosen.add,
        ),
        size: size,
        scale: scale,
      );
      return chosen;
    }

    testWidgets('subjects in order, extras apart, each row its own deck', (
      tester,
    ) async {
      final chosen = await open(
        tester,
        FakeRecallApi([testCard()], decks: decks),
      );
      final tops = [
        for (final finder in [
          automatic,
          row(3),
          find.text('Machine learning'),
          row(2), // Module 2 before Module 10
          row(1),
          find.text('Only when you pick them'),
          row(4),
        ])
          tester.getTopLeft(finder).dy,
      ];
      expect(tops, [...tops]..sort());
      expect(tops.toSet(), hasLength(tops.length));
      expect(find.text('Portuguese'), findsOneWidget);
      expect(find.textContaining('Opt-in'), findsNothing);

      await tester.tap(automatic);
      await tester.tap(row(1));
      await tester.tap(row(4));
      expect(chosen, [null, 1, 4]);
    });

    testWidgets('no counts, and an unknown count is not called empty', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final api = FakeRecallApi([testCard()], decks: decks)
        ..deckCounts = const {1: (due: 4, neu: 1), 2: (due: 0, neu: 0)};
      await open(tester, api);
      expect(studyCount, findsNothing);
      expect(find.text('4'), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('Module 2 Vectors, nothing waiting')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('nothing waiting')),
        findsNWidgets(3),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, api..failDeckCounts = true);
      expect(row(1), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('nothing waiting')), findsNothing);
      semantics.dispose();
    });

    testWidgets('a long list can be searched, by any part of the name', (
      tester,
    ) async {
      final search = find.byKey(const Key('recall_deck_search'));
      await open(tester, FakeRecallApi([testCard()], decks: decks));
      expect(search, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      final chosen = await open(
        tester,
        FakeRecallApi(
          [testCard()],
          decks: [
            ...decks,
            for (var i = 0; i < DecksScreen.searchFrom; i++)
              DeckRow(deckId: 100 + i, name: 'Synthetic $i'),
          ],
        ),
      );
      await tester.enterText(search, 'learning attention');
      await tester.pumpAndSettle();
      expect(row(1), findsNothing);
      await tester.enterText(search, 'machine learning::module 10');
      await tester.pumpAndSettle();
      expect(row(1), findsOneWidget);
      expect(row(2), findsNothing);
      await tester.enterText(search, 'portuguese');
      await tester.pumpAndSettle();
      await tester.tap(row(4));
      expect(chosen, [4]);
      await tester.enterText(search, 'not a deck');
      await tester.pumpAndSettle();
      expect(find.text('No deck with that name.'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear'));
      await tester.pumpAndSettle();
      expect(row(3), findsOneWidget);
    });

    testWidgets('an account without decks is told so', (tester) async {
      await open(tester, FakeRecallApi([], decks: const []));
      expect(find.text('No decks yet.'), findsOneWidget);
    });

    for (final (size, scale) in _sizes) {
      testWidgets(
        'names stay whole and easy to hit at ${size.width.toInt()}dp ${scale}x',
        (tester) async {
          final chosen = await open(
            tester,
            FakeRecallApi([testCard()], decks: decks),
            size: size,
            scale: scale,
          );
          for (final id in [1, 4]) {
            await tester.ensureVisible(row(id));
            await tester.pumpAndSettle();
            expect(tester.getSize(row(id)).height, greaterThanOrEqualTo(48));
            await tester.tap(row(id));
          }
          expect(chosen, [1, 4]);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('Stats', () {
    const topic = ConceptNodeInfo(
      nodeId: 'models',
      title: 'Models and generalization across unfamiliar examples',
      module: 'Training',
    );
    final page = ConceptPage(
      nodeId: topic.nodeId,
      title: topic.title,
      bodyHtml: '<p>A model should work on examples it has not seen.</p>',
      updatedAt: _now,
    );
    List<ReviewLogEntry> day(int ago, int count, int passed, {String? guid}) =>
        [
          for (var i = 0; i < count; i++)
            ReviewLogEntry(
              guid: guid,
              at: _now.subtract(Duration(days: ago)),
              rating: i < passed ? 3 : 1,
            ),
        ];

    /// 82 of 100 in July, 90 of 100 now, and one topic he keeps missing.
    FakeRecallApi history() => FakeRecallApi([testCard()])
      ..reviewLog = [
        ...day(154, 200, 164),
        ...day(20, 200, 184),
        ...day(2, 10, 5, guid: 'g1'),
      ]
      ..noteTags = const {'g1': 'node::models'}
      ..conceptNodes = const [topic]
      ..conceptPages = [page];

    Future<void> open(
      WidgetTester tester,
      FakeRecallApi api, {
      Size size = const Size(390, 844),
      double scale = 1,
      GlobalKey<StatsScreenState>? key,
    }) => show(
      tester,
      api,
      (controller) => StatsScreen(
        key: key,
        api: api,
        controller: controller,
        clock: () => _now,
      ),
      size: size,
      scale: scale,
    );
    final weak = find.text(topic.title);

    testWidgets('answers in a sentence, a line and what to read again', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final api = history();
      await open(tester, api);
      expect(find.text('You’re remembering more.'), findsOneWidget);
      expect(
        find.text(
          'In the last four weeks, 90 of every 100 cards came back right. '
          'In July it was\u00A082.',
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(
          'Out of every 100 cards you remembered 82 in July and 90 now.',
        ),
        findsOneWidget,
      );
      expect(find.text('Missed 5 of 10'), findsOneWidget);
      await tester.ensureVisible(weak);
      await tester.pumpAndSettle();
      await tester.tap(weak);
      await tester.pumpAndSettle();
      expect(
        tester.widget<PrimerScreen>(find.byType(PrimerScreen)).page,
        same(page),
      );
      expect(api.applied, isEmpty);
      semantics.dispose();
    });

    testWidgets('too little history is no number, never zero', (tester) async {
      final api = history()..reviewLog = day(1, 3, 0);
      await open(tester, api);
      expect(find.text('Too early to tell.'), findsOneWidget);
      expect(find.byType(MemoryChart), findsNothing);
      expect(find.textContaining(RegExp(r'\d')), findsNothing);
    });

    testWidgets('a first month gives the number without a comparison', (
      tester,
    ) async {
      await open(tester, history()..reviewLog = day(5, 40, 36));
      expect(
        find.text(
          'In the last four weeks, 90 of every 100 cards came back right.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('it was'), findsNothing);
    });

    testWidgets('a failed history says so, then recovers', (tester) async {
      final api = history()..failReviewLog = true;
      await open(tester, api);
      expect(find.text('Couldn’t load your history.'), findsOneWidget);
      expect(find.textContaining('remembering'), findsNothing);
      api.failReviewLog = false;
      await tester.tap(find.byKey(const Key('recall_stats_retry')));
      await tester.pumpAndSettle();
      expect(find.text('You’re remembering more.'), findsOneWidget);
      expect(find.text('Couldn’t load your history.'), findsNothing);
    });

    testWidgets('failed topics leave the answer standing', (tester) async {
      await open(tester, history()..failPages = true);
      expect(find.text('You’re remembering more.'), findsOneWidget);
      expect(find.byType(MemoryChart), findsOneWidget);
      expect(find.text('Worth reading again'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('one miss is not a weak topic', (tester) async {
      final api = history()..reviewLog = day(2, 10, 9, guid: 'g1');
      await open(tester, api);
      expect(weak, findsNothing);
    });

    testWidgets('coming back reuses the history, pulling down reads it anew', (
      tester,
    ) async {
      final api = history();
      final key = GlobalKey<StatsScreenState>();
      Iterable<int> reads() => api.reviewLogReads.where(
        (days) => days == StatsService.reviewLogDays,
      );
      await open(tester, api, key: key);
      expect(reads(), hasLength(1));
      unawaited(key.currentState!.reload());
      await tester.pumpAndSettle();
      expect(reads(), hasLength(1));
      await tester.fling(find.byType(MemoryChart), const Offset(0, 400), 1200);
      await tester.pumpAndSettle();
      expect(reads(), hasLength(2));
    });

    for (final (size, scale) in _sizes) {
      testWidgets('fits at ${size.width.toInt()}dp ${scale}x', (tester) async {
        await open(tester, history(), size: size, scale: scale);
        expect(tester.takeException(), isNull);
        await tester.scrollUntilVisible(
          weak,
          200,
          scrollable: find
              .descendant(
                of: find.byKey(const PageStorageKey('recall_stats')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(weak.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
