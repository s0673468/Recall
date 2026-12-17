import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/backlog_catch_up.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/catch_up_state.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';

import 'support/recall_test_harness.dart';

void main() {
  // The former single recall_test.dart initialized the test binding for every
  // test, because it also declared testWidgets. Keep that environment.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReviewController catch-up', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('the finish date counts cards already scheduled to come due', (
      tester,
    ) async {
      final api = FakeRecallApi(_catchUpQueue(61))
        ..deckCounts = {1: (due: 61, neu: 0)}
        ..dueDates = [
          DateTime.utc(2026, 8, 5, 6),
          for (var day = 1; day <= 30; day++)
            for (var i = 0; i < 10; i++) DateTime.utc(2026, 8, 5 + day, 12),
        ];
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(api.lastDueDateDeckIds, {1});
      // The card already due this morning is in the pile, not counted again.
      expect(controller.state.catchUp.upcomingDue, hasLength(300));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(body: StudyScreen(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      // 61 waiting, 20 today, then 10 more come due each day: 10 Aug, not
      // the 8 Aug a plain 61 / 20 would promise.
      expect(
        find.text('61 waiting · 20 a day clears it by 10 Aug'),
        findsOneWidget,
      );
    });

    testWidgets('without due dates the finish date counts only the pile', (
      tester,
    ) async {
      final api = FakeRecallApi(_catchUpQueue(61))
        ..deckCounts = {1: (due: 61, neu: 0)}
        ..failDueDates = true;
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.catchUp.isActive, isTrue);
      expect(controller.state.catchUp.upcomingDue, isEmpty);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(body: StudyScreen(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('61 waiting · 20 a day clears it by 8 Aug'),
        findsOneWidget,
      );
    });

    test(
      'starts automatically and allows opt-out without scheduling writes',
      () async {
        final api = FakeRecallApi(_catchUpQueue(82));
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: LocalReviewStore(),
          clock: () => DateTime.utc(2026, 8, 5, 12),
        );
        addTearDown(controller.dispose);

        await controller.load();
        expect(controller.state.catchUp.isActive, isTrue);
        expect(api.applied, isEmpty);
        final ordinaryIds = api.queue.map((card) => card.id).toList();

        await controller.startCatchUp();
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.queue, hasLength(BacklogCatchUp.dailyCap));
        expect(api.applied, isEmpty);

        await controller.showAll();
        expect(controller.state.catchUp.isDismissed, isTrue);
        expect(controller.state.queue.map((card) => card.id), ordinaryIds);
        expect(api.applied, isEmpty);
      },
    );

    test(
      'does not reintroduce a card reviewed before catch-up opt-in',
      () async {
        final queue = _catchUpQueue(82);
        final reviewed = queue.first;
        final api = FakeRecallApi(queue);
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: LocalReviewStore(),
          clock: () => DateTime.utc(2026, 8, 5, 12),
        );
        addTearDown(controller.dispose);

        await controller.load();
        await controller.showAll();
        controller.flip();
        await controller.rate(Rating.good);
        await controller.syncPending();
        expect(await controller.store.outbox(), isEmpty);

        await controller.startCatchUp();

        expect(controller.state.catchUp.dueCount, 81);
        expect(
          controller.state.queue.any((card) => card.id == reviewed.id),
          isFalse,
        );
      },
    );

    test(
      'filters a pending review before catch-up eligibility and ordering',
      () async {
        final queue = _catchUpQueue(82);
        final api = FakeRecallApi(queue)..failApplyReview = true;
        final store = LocalReviewStore();
        await enqueuePendingReview(store: store, api: api, card: queue.first);
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: store,
          clock: () => DateTime.utc(2026, 8, 5, 12),
        );
        addTearDown(controller.dispose);

        await controller.load();

        expect(
          controller.state.queue.any((card) => card.id == queue.first.id),
          isFalse,
        );
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.catchUp.dueCount, 81);
      },
    );

    testWidgets('Keep going opens the rest locally after today’s cap', (
      tester,
    ) async {
      final store = LocalReviewStore();
      await store.saveCatchUpState(
        const CatchUpLocalState(
          mode: CatchUpMode.active,
          dayKey: '2026-08-05',
          completedToday: 20,
        ),
      );
      final api = FakeRecallApi(_catchUpQueue(61));
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(body: StudyScreen(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('61 waiting · 20 a day clears it by 9 Aug'),
        findsOneWidget,
      );
      // Same finish actions as the web: no Reload beside "Keep going".
      expect(find.text('Reload'), findsNothing);
      await tester.tap(find.text('Keep going'));
      await tester.pumpAndSettle();
      expect(controller.state.queue, hasLength(61));
      expect(controller.state.catchUp.isDismissed, isTrue);
      expect(controller.state.catchUp.completedToday, 20);
      expect((await store.loadCatchUpState()).mode, CatchUpMode.dismissed);
      expect(api.applied, isEmpty);
    });

    test('normal mode preserves due/new order below the threshold', () async {
      final due = testCard(
        id: 901,
        state: 2,
        stability: 5,
        due: DateTime.utc(2026, 8, 5, 11),
        lastReview: DateTime.utc(2026, 8, 1),
      );
      final fresh = testCard(id: 902, state: 0);
      final api = FakeRecallApi([due, fresh]);
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.state.catchUp.shouldOffer, isFalse);
      expect(controller.state.queue.map((card) => card.id), [901, 902]);
      expect(api.applied, isEmpty);
    });

    test(
      'clears local catch-up mode when the fetched backlog is empty',
      () async {
        final api = FakeRecallApi(_catchUpQueue(82));
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: LocalReviewStore(),
          clock: () => DateTime.utc(2026, 8, 5, 12),
        );
        addTearDown(controller.dispose);

        await controller.load();
        await controller.startCatchUp();
        expect(controller.state.catchUp.isActive, isTrue);

        api.queue.clear();
        await controller.refresh();

        expect(controller.state.catchUp.isNone, isTrue);
        expect(
          await controller.store.loadCatchUpState(),
          CatchUpLocalState.none,
        );
      },
    );

    test('undo restores the catch-up slot and local progress', () async {
      final api = FakeRecallApi(_catchUpQueue(82));
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);

      await controller.load();
      await controller.startCatchUp();
      api.beforeQueue = () async => throw StateError('offline');
      await controller.refresh();
      expect(controller.state.offline, isTrue);
      final before = controller.state.catchUp;
      controller.flip();
      await controller.rate(Rating.good);
      expect(controller.state.catchUp.completedToday, 1);

      await controller.undo();

      expect(controller.state.catchUp, before);
      expect(
        await controller.store.loadCatchUpState(),
        isNot(equals(CatchUpLocalState.none)),
      );
      expect(controller.state.current, isNotNull);
    });

    test(
      'undo restores progress when the final catch-up card clears the mode',
      () async {
        final now = DateTime.utc(2026, 8, 5, 12);
        final store = LocalReviewStore();
        await store.saveCatchUpState(
          CatchUpLocalState(
            mode: CatchUpMode.active,
            dayKey: '2026-08-05',
            completedToday: 19,
          ),
        );
        final api = FakeRecallApi([
          testCard(
            id: 904,
            state: 2,
            stability: 5,
            difficulty: 5,
            due: now.subtract(const Duration(hours: 1)),
            lastReview: now.subtract(const Duration(days: 1)),
          ),
        ]);
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: store,
          clock: () => now,
        );
        addTearDown(controller.dispose);

        await controller.load();
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.catchUp.completedToday, 19);
        api.beforeQueue = () async => throw StateError('offline');
        await controller.refresh();
        expect(controller.state.offline, isTrue);
        controller.flip();
        await controller.rate(Rating.good);
        expect(controller.state.catchUp.isNone, isTrue);

        await controller.undo();

        final restored = await store.loadCatchUpState();
        expect(restored.mode, CatchUpMode.active);
        expect(restored.completedToday, 19);
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.catchUp.completedToday, 19);
      },
    );

    test(
      'resets catch-up daily progress at São Paulo midnight without reload',
      () async {
        var now = DateTime.utc(2026, 8, 5, 23, 30);
        final store = LocalReviewStore();
        final controller = ReviewController(
          api: FakeRecallApi(_catchUpQueue(82)),
          engine: FsrsEngine(),
          store: store,
          clock: () => now,
        );
        addTearDown(controller.dispose);

        await controller.load();
        await controller.startCatchUp();
        controller.flip();
        await controller.rate(Rating.good);
        expect((await store.loadCatchUpState()).completedToday, 1);

        now = DateTime.utc(2026, 8, 6, 2, 59, 59);
        controller.flip();
        await controller.rate(Rating.good);
        final beforeReset = await store.loadCatchUpState();
        expect(beforeReset.dayKey, '2026-08-05');
        expect(beforeReset.completedToday, 2);

        now = DateTime.utc(2026, 8, 6, 3);
        controller.flip();
        await controller.rate(Rating.good);

        final state = await store.loadCatchUpState();
        expect(state.dayKey, '2026-08-06');
        expect(state.completedToday, 1);
        expect(controller.state.catchUp.completedToday, 1);
      },
    );

    test('an older overlapping load cannot replace the newer queue', () async {
      final first = testCard(id: 901, deckId: 1, state: 2);
      final second = testCard(id: 902, deckId: 2, state: 2);
      final api = FakeRecallApi([first, second])..failApplyReview = true;
      final store = _GatedCatchUpStore();
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);

      final firstLoad = controller.load();
      await store.catchUpLoadStarted.future;
      await enqueuePendingReview(store: store, api: api, card: first);

      await controller.selectDeck(2);
      expect(controller.state.deckFilter, 2);
      expect(controller.state.queue.map((card) => card.id), [902]);

      store.releaseCatchUpLoad.complete();
      await firstLoad;
      expect(controller.state.deckFilter, 2);
      expect(controller.state.queue.map((card) => card.id), [902]);
    });

    testWidgets(
      'quiet Study keeps settings reachable after the queue is complete',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final controller = ReviewController(
          api: FakeRecallApi([]),
          engine: FsrsEngine(),
          store: LocalReviewStore(),
        );
        addTearDown(controller.dispose);
        await controller.load();
        var settingsOpened = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            home: Scaffold(
              body: StudyScreen(
                controller: controller,
                nativeIos: false,
                onOpenSettings: () => settingsOpened = true,
              ),
            ),
          ),
        );
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        expect(find.text('Flag card'), findsNothing);
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(settingsOpened, isTrue);
      },
    );

    testWidgets('quiet Study session options preserve explicit catch-up', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final controller = ReviewController(
        api: FakeRecallApi(_catchUpQueue(82)),
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(
            body: StudyScreen(controller: controller, nativeIos: false),
          ),
        ),
      );
      expect(find.text('Large due backlog'), findsNothing);
      expect(find.text('Start catch-up'), findsNothing);
      await tester.tap(find.byTooltip('Session options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review all due cards'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Session options'));
      await tester.pumpAndSettle();
      expect(find.text('Start catch-up'), findsOneWidget);
      expect(controller.state.catchUp.isActive, isFalse);
      await tester.tap(find.text('Start catch-up'));
      await tester.pumpAndSettle();
      expect(controller.state.catchUp.isActive, isTrue);
      expect(controller.state.queue, hasLength(20));
      expect(find.text('Show answer'), findsOneWidget);
    });

    testWidgets('study shows the daily plan and earliest due card', (
      tester,
    ) async {
      final controller = ReviewController(
        api: FakeRecallApi(_catchUpQueue(82)),
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(splashFactory: InkRipple.splashFactory),
          home: Scaffold(body: StudyScreen(controller: controller)),
        ),
      );

      expect(controller.state.catchUp.isActive, isTrue);
      expect(find.text('Large due backlog'), findsNothing);
      expect(find.text('Start catch-up'), findsNothing);
      expect(find.text('Show all'), findsNothing);
      expect(
        find.text('82 waiting · 20 a day clears it by 9 Aug'),
        findsOneWidget,
      );
      expect(controller.state.current!.id, 1081);
      expect(find.byKey(const Key('recall_study_card')), findsOneWidget);
      expect(find.text('Show answer'), findsOneWidget);
    });
  });
}

List<ReviewCard> _catchUpQueue(int count) {
  final now = DateTime.utc(2026, 8, 5, 12);
  return [
    for (var i = 0; i < count; i++)
      testCard(
        id: 1000 + i,
        state: 2,
        stability: (i + 1).toDouble(),
        difficulty: 5,
        due: now.subtract(Duration(hours: i + 1)),
        lastReview: now.subtract(Duration(days: i + 1)),
      ),
  ];
}

/// Holds the first catch-up state read so a newer deck load can win while an
/// older load is still building its presentation-only queue.
class _GatedCatchUpStore extends LocalReviewStore {
  final Completer<void> catchUpLoadStarted = Completer<void>();
  final Completer<void> releaseCatchUpLoad = Completer<void>();
  bool _gateNextCatchUpLoad = true;

  @override
  Future<CatchUpLocalState> loadCatchUpState() async {
    if (_gateNextCatchUpLoad) {
      _gateNextCatchUpLoad = false;
      catchUpLoadStarted.complete();
      await releaseCatchUpLoad.future;
    }
    return super.loadCatchUpState();
  }
}
