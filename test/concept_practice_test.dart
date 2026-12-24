import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/practice_service.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/remediation_rows.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/try_it.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/recall_test_harness.dart';

class PracticeApi extends FakeRecallApi {
  PracticeApi()
    : super(
        [],
        decks: const [
          DeckRow(deckId: 1, name: 'ML'),
          DeckRow(deckId: 2, name: 'Opt-in::Portuguese'),
          DeckRow(deckId: 3, name: 'Portuguese'),
          DeckRow(deckId: 4, name: 'Experimental::Trial'),
        ],
      );
  Set<int> hidden = {};
  @override
  Future<Set<int>> fetchHiddenCardIds() async => hidden;
}

final now = DateTime.utc(2026, 11, 2, 3);
PracticeApi practiceApi({List<String> topics = const ['a']}) {
  final tags = topics.map((id) => 'node::$id').join(' ');
  return PracticeApi()
    ..practiceCards = [testCard(tags: tags), testCard(id: 2, tags: tags)]
    ..noteTags = {'g1': tags, 'g2': tags}
    ..conceptNodes = [
      for (final id in topics)
        ConceptNodeInfo(nodeId: id, title: 'Topic $id', module: 'Examples'),
    ]
    ..conceptPages = [
      for (final id in topics)
        ConceptPage(
          nodeId: id,
          title: 'Reading $id',
          bodyHtml: '<p>Sample example.</p>',
          updatedAt: now,
        ),
    ]
    ..reviewLog = [
      ReviewLogEntry(
        cardId: 1,
        guid: 'g1',
        at: now.subtract(const Duration(seconds: 1)),
        rating: 1,
      ),
      ReviewLogEntry(cardId: 2, guid: 'g2', at: now, rating: 1),
      for (var i = 0; i < 2; i++)
        ReviewLogEntry(cardId: 1, guid: 'g1', at: now, rating: 3),
    ];
}

Future<ReviewController> practiceController(
  PracticeApi api, {
  int? deck,
}) async {
  final controller = ReviewController(
    api: api,
    engine: FsrsEngine(),
    store: LocalReviewStore(),
    clock: () => now,
  );
  addTearDown(controller.dispose);
  await controller.load(deckId: deck);
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<List<PracticeTopic>> choices(PracticeApi api, {int? deck}) async =>
      loadPractice(
        api: api,
        controller: await practiceController(api, deck: deck),
        now: now,
      );

  test(
    'requires four reviews, two São Paulo dates and a usable page',
    () async {
      final api = practiceApi();
      expect((await choices(api)).single.cards.map((c) => c.id), [1, 2]);
      expect(await choices(practiceApi()..reviewLog.removeLast()), isEmpty);
      expect(
        await choices(
          practiceApi()
            ..reviewLog[0] = ReviewLogEntry(
              cardId: 1,
              guid: 'g1',
              at: now,
              rating: 1,
            ),
        ),
        isEmpty,
      );
      expect(await choices(practiceApi()..conceptPages.clear()), isEmpty);
      expect(
        await choices(
          practiceApi()
            ..conceptPages = [
              ConceptPage(
                nodeId: 'a',
                title: 'A',
                bodyHtml: ' ',
                updatedAt: now,
              ),
            ],
        ),
        isEmpty,
      );
    },
  );

  test(
    'hidden, unavailable and other opt-in cards cannot qualify a topic',
    () async {
      expect(await choices(practiceApi()..hidden = {2}), isEmpty);
      expect(await choices(practiceApi()..practiceCards.removeLast()), isEmpty);
      final api = practiceApi()
        ..practiceCards[1] = testCard(id: 2, deckId: 2, tags: 'node::a');
      expect(await choices(api), isEmpty);
      expect(await choices(api, deck: 1), isEmpty);
      expect(await choices(api, deck: 2), hasLength(1));
      // The legacy manual roots stay out of automatic study as well.
      for (final manual in [3, 4]) {
        final legacy = practiceApi()
          ..practiceCards[1] = testCard(id: 2, deckId: manual, tags: 'node::a');
        expect(await choices(legacy), isEmpty);
        expect(await choices(legacy, deck: manual), hasLength(1));
      }
    },
  );

  test('last pending miss qualifies once and Undo revokes it', () async {
    final api = practiceApi()..reviewLog.removeAt(1);
    final card = testCard(
      id: 2,
      tags: 'node::a',
      state: 2,
      reps: 3,
      due: now.subtract(const Duration(days: 1)),
    );
    api.queue.add(card);
    api.server.seed(card);
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      clock: () => now,
      reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
    );
    addTearDown(controller.dispose);
    await controller.load();
    controller.flip();
    await controller.rate(Rating.again);
    Future<List<PracticeTopic>> topics() =>
        loadPractice(api: api, controller: controller, now: now);
    expect((await topics()).single.cards.map((card) => card.id), [1, 2]);
    expect(api.applied, isEmpty);
    await controller.undo();
    expect(await topics(), isEmpty);
  });

  test('one topic can be asked for by name', () async {
    final api = practiceApi(topics: ['a', 'b']);
    final controller = await practiceController(api);
    Future<List<PracticeTopic>> only(String id) =>
        loadPractice(api: api, controller: controller, now: now, nodeId: id);
    expect((await only('b')).single.node.nodeId, 'b');
    expect((await only('b')).single.cards.map((c) => c.id), [1, 2]);
    expect(await only('missing'), isEmpty);
  });

  group('Try it, after an explainer', () {
    Future<void> read(
      WidgetTester tester,
      PracticeApi api, {
      bool tryIt = true,
    }) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = await practiceController(api);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: 2,
            maxScaleFactor: 2,
            child: PracticeScope(
              controller: controller,
              api: api,
              clock: () => now,
              child: child!,
            ),
          ),
          home: PrimerScreen(
            page: api.conceptPages.first,
            conceptNodes: api.conceptNodes,
            tryIt: tryIt,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    Finder faces() => find.descendant(
      of: find.byType(TryIt),
      matching: find.byType(CardFace),
    );

    testWidgets('asks, answers, goes on, and saves nothing', (tester) async {
      final api = practiceApi();
      await read(tester, api);
      Future<void> press(String words) async {
        await tester.ensureVisible(find.text(words));
        await tester.pumpAndSettle();
        await tester.tap(find.text(words));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      final [first, second] = api.practiceCards;
      expect(tester.widget<CardFace>(faces()).html, first.front);
      await press('Show answer');
      expect(tester.widget<CardFace>(faces().last).html, first.back);
      await press('Another one');
      expect(tester.widget<CardFace>(faces()).html, second.front);
      await press('Show answer');
      expect(find.text('Another one'), findsNothing);
      expect(find.text('Show answer'), findsNothing);
      for (final word in ['Again', 'Hard', 'Good', 'Easy']) {
        expect(find.text(word), findsNothing);
      }
      expect(api.applied, isEmpty);
      expect(await LocalReviewStore().outbox(), isEmpty);
    });

    testWidgets('stays away from a card he is in the middle of', (
      tester,
    ) async {
      await read(tester, practiceApi(), tryIt: false);
      expect(find.byType(TryIt), findsNothing);
    });

    testWidgets('never shows the answer of a card still to come', (
      tester,
    ) async {
      final api = practiceApi();
      // Card 1 is open in Study; card 2 was missed on two days, today included.
      api.queue.add(api.practiceCards.first);
      api.reviewLog.add(
        ReviewLogEntry(
          cardId: 2,
          guid: 'g2',
          at: now.subtract(const Duration(days: 1)),
          rating: 1,
        ),
      );
      await read(tester, api);
      expect(
        tester.widget<CardFace>(faces()).html,
        api.practiceCards.last.front,
      );
      expect(find.text('Another one'), findsNothing);
    });

    test('nor of one that is due today but not in this deck', () async {
      final api = practiceApi();
      api.reviewLog
        ..clear()
        ..addAll([
          for (final days in [1, 2, 3, 4])
            for (final card in [1, 2])
              ReviewLogEntry(
                cardId: card,
                guid: 'g$card',
                at: now.subtract(Duration(days: days)),
                rating: 1,
              ),
        ]);
      api.practiceCards = [
        testCard(tags: 'node::a', due: now.add(const Duration(hours: 1))),
        testCard(id: 2, tags: 'node::a', due: now.add(const Duration(days: 3))),
      ];
      final [topic] = await loadPractice(
        api: api,
        controller: await practiceController(api),
        now: now,
      );
      expect(topic.cards.map((card) => card.id), [2]);
    });

    testWidgets('waits behind what the end of a session says to reread', (
      tester,
    ) async {
      final api = practiceApi();
      final controller = await practiceController(api);
      await controller.store.enqueueRemediation(['a']);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          builder: (context, child) => PracticeScope(
            controller: controller,
            api: api,
            clock: () => now,
            child: child!,
          ),
          home: Scaffold(
            body: RemediationSection(
              api: api,
              store: controller.store,
              revision: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reading a'));
      await tester.pumpAndSettle();
      expect(find.text('Try it'), findsOneWidget);
    });

    testWidgets('a topic without missed cards ends with its last line', (
      tester,
    ) async {
      await read(tester, practiceApi()..reviewLog.clear());
      expect(find.text('Try it'), findsNothing);
    });

    testWidgets('no connection leaves the explainer whole', (tester) async {
      await read(tester, practiceApi()..failReviewLog = true);
      expect(find.text('Sample example.'), findsOneWidget);
      expect(find.text('Try it'), findsNothing);
    });
  });
}
