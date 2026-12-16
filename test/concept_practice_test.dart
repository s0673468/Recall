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
import 'package:health_anki_flutter/features/review/presentation/screens/stats_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/concept_practice.dart';
import 'package:house_style/house_style.dart';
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

  for (final stats in [true, false]) {
    testWidgets(
      'read-only practice from ${stats ? "Stats" : "All caught up"}',
      (tester) async {
        tester.view.physicalSize = const Size(320, 680);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final api = practiceApi(topics: ['a', 'b', 'c', 'd']);
        final controller = await practiceController(api);
        await controller.store.enqueueRemediation(['b']);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: stats
                  ? StatsScreen(
                      api: api,
                      controller: controller,
                      clock: () => now,
                    )
                  : StudyScreen(
                      controller: controller,
                      api: api,
                      store: controller.store,
                    ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> use(String label) async {
          await tester.ensureVisible(find.text(label));
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        if (!stats) {
          await tester.scrollUntilVisible(
            find.byType(ConceptPractice),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
        }
        expect(find.text('1 of 3'), findsOneWidget);
        for (final id in ['b', 'c', 'a', 'b']) {
          await use('Next topic');
          expect(
            find.descendant(
              of: find.byType(ConceptPractice),
              matching: find.text('Topic $id'),
            ),
            findsOneWidget,
          );
        }
        final faces = find.descendant(
          of: find.byType(ConceptPractice),
          matching: find.byType(CardFace),
        );
        expect(
          tester.widget<CardFace>(faces).html,
          api.practiceCards.first.front,
        );
        await use('Show answer');
        expect(
          tester.widget<CardFace>(faces.last).html,
          api.practiceCards.first.back,
        );
        await use('Next card');
        expect(faces, findsOneWidget);
        await use('Show answer');
        await use('Read explanation');
        expect(
          tester.widget<PrimerScreen>(find.byType(PrimerScreen)).page.nodeId,
          'b',
        );
        expect(await controller.store.remediationQueue(), isEmpty);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ConceptPractice),
            matching: find.text('Topic b'),
          ),
          findsOneWidget,
        );
        expect(api.applied, isEmpty);
        expect(await controller.store.outbox(), isEmpty);
      },
    );
  }
}
