import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthChangeEvent, AuthState;

import 'package:health_anki_flutter/features/review/application/backlog_catch_up.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/catch_up_state.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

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
        ..scheduledDueDates = [
          (deckId: 1, due: DateTime.utc(2026, 8, 5, 6)),
          ..._daily(1, perDay: 10),
        ];
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      // The read runs beside the load; its result reaches the screen after.
      await tester.pump();
      expect(api.lastDueDateDeckIds, {1});
      // The card already due this morning is in the pile, not counted again.
      expect(controller.state.catchUp.upcomingDue, hasLength(300));
      await _pumpStudy(tester, controller);
      // 61 waiting, 20 today, then 10 more come due each day: 10 Aug, not
      // the 8 Aug a plain 61 / 20 would promise.
      expect(controller.state.catchUp.daysToClear(controller.clock()), 5);
      expect(find.textContaining('clears it by'), findsNothing);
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
      await tester.pump();
      expect(api.deckDueDateReads, 1); // attempted, and it failed
      expect(controller.state.catchUp.isActive, isTrue);
      expect(controller.state.catchUp.upcomingDue, isEmpty);
      await _pumpStudy(tester, controller);
      expect(controller.state.catchUp.daysToClear(controller.clock()), 3);
      expect(find.textContaining('clears it by'), findsNothing);
    });

    testWidgets('with a deck selected the finish date counts only that deck', (
      tester,
    ) async {
      // Deck 2 is small and quiet; deck 1 keeps the shared plan running and
      // has 30 cards coming due every day.
      final api =
          FakeRecallApi(
              [
                ..._catchUpQueue(40),
                ..._catchUpQueue(30, deckId: 2, firstId: 2000),
              ],
              decks: const [
                DeckRow(deckId: 1, name: 'ML'),
                DeckRow(deckId: 2, name: 'Stats'),
              ],
            )
            ..deckCounts = {1: (due: 40, neu: 0), 2: (due: 30, neu: 0)}
            ..scheduledDueDates = [
              ..._daily(1, perDay: 30),
              ..._daily(2, perDay: 2),
            ];
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await tester.pump();
      expect(controller.state.catchUp.isActive, isTrue);
      await controller.selectDeck(2);
      await tester.pump();
      expect(controller.state.catchUp.dueCount, 30);
      expect(controller.state.catchUp.upcomingDue, hasLength(60));
      expect(api.deckDueDateReads, 1); // the deck switch reuses today's read
      await _pumpStudy(tester, controller);
      // 30 waiting, 20 today, then 2 a day: done tomorrow. Counting deck 1's
      // 30 a day would push the date into September.
      expect(controller.state.catchUp.daysToClear(controller.clock()), 1);
      expect(find.textContaining('clears it by'), findsNothing);
    });

    testWidgets('a running plan counts coming cards below 60 waiting', (
      tester,
    ) async {
      // The last days of a plan: fewer than 60 left, so only the saved plan
      // shows the line, and its date must not slide back to pile-only.
      final store = LocalReviewStore();
      await store.saveCatchUpState(
        CatchUpLocalState(
          mode: CatchUpMode.active,
          dayKey: BacklogCatchUp.dayKey(DateTime.utc(2026, 8, 5, 12)),
        ),
      );
      final api = FakeRecallApi(_catchUpQueue(30))
        ..deckCounts = {1: (due: 30, neu: 0)}
        ..scheduledDueDates = _daily(1, perDay: 15);
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await tester.pump();
      expect(controller.state.catchUp.isActive, isTrue);
      expect(api.deckDueDateReads, 1);
      await _pumpStudy(tester, controller);
      // 30 waiting, 20 today, 15 more a day: 7 Aug, not the pile-only 6 Aug.
      expect(controller.state.catchUp.daysToClear(controller.clock()), 2);
      expect(find.textContaining('clears it by'), findsNothing);
    });

    testWidgets('due dates are read once per study day, never reused after', (
      tester,
    ) async {
      var now = DateTime.utc(2026, 8, 5, 12);
      final api = FakeRecallApi(_catchUpQueue(61))
        ..deckCounts = {1: (due: 61, neu: 0)}
        ..scheduledDueDates = _daily(1, perDay: 10);
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => now,
      );
      addTearDown(controller.dispose);
      await controller.load();
      await tester.pump();
      await controller.refresh();
      await tester.pump();
      expect(api.deckDueDateReads, 1); // same study day: reused
      expect(controller.state.catchUp.upcomingDue, hasLength(300));
      // Next São Paulo day, and today's read fails: yesterday's list is not
      // shown in its place.
      now = DateTime.utc(2026, 8, 6, 12);
      api.failDueDates = true;
      await controller.refresh();
      await tester.pump();
      expect(api.deckDueDateReads, 2);
      expect(controller.state.catchUp.upcomingDue, isEmpty);
    });

    testWidgets('a due-date read that never answers delays nothing', (
      tester,
    ) async {
      final api = FakeRecallApi(_catchUpQueue(61))
        ..deckCounts = {1: (due: 61, neu: 0)}
        ..scheduledDueDates = _daily(1, perDay: 10)
        ..deckDueDatesGate = Completer<void>().future;
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      var loaded = false;
      unawaited(controller.load().then((_) => loaded = true));
      // No time passes: the first card is there without waiting on the read.
      await tester.pump();
      expect(loaded, isTrue);
      expect(controller.state.loading, isFalse);
      expect(controller.state.current, isNotNull);
      expect(api.deckDueDateReads, 1);
      final stopped = api.lastDeckDueDatesStopped!;
      expect(stopped(), isFalse);
      // After 4 s the read is given up, and its paging told to stop.
      await tester.pump(const Duration(seconds: 4));
      expect(stopped(), isTrue);
      expect(controller.state.catchUp.upcomingDue, isEmpty);
      // Reviewing goes on meanwhile.
      controller.flip();
      await controller.rate(Rating.good);
      expect(controller.state.reviewedThisSession, 1);
    });

    testWidgets(
      'a slow due-date read updates the date in place when it lands',
      (tester) async {
        final gate = Completer<void>();
        final api = FakeRecallApi(_catchUpQueue(61))
          ..deckCounts = {1: (due: 61, neu: 0)}
          ..scheduledDueDates = _daily(1, perDay: 10)
          ..deckDueDatesGate = gate.future;
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: LocalReviewStore(),
          clock: () => DateTime.utc(2026, 8, 5, 12),
        );
        addTearDown(controller.dispose);
        await controller.load();
        await tester.pump();
        // The session is up with the pile-only estimate while the read is held.
        expect(api.deckDueDateReads, 1);
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.catchUp.upcomingDue, isEmpty);
        final queue = controller.state.queue;
        final current = controller.state.current;
        final index = controller.state.index;
        expect(current, isNotNull);

        gate.complete();
        await tester.pump();
        await tester.pump();

        // Only the estimate changes: same queue, same card, same place.
        expect(controller.state.catchUp.upcomingDue, hasLength(300));
        expect(controller.state.queue, same(queue));
        expect(controller.state.current?.id, current!.id);
        expect(controller.state.index, index);
        expect(api.deckDueDateReads, 1);
      },
    );

    test('a read that spans an account switch is not kept', () async {
      final now = DateTime.utc(2026, 8, 5, 12);
      final api = _TwoAccountsApi(_catchUpQueue(61))
        ..deckCounts = {1: (due: 61, neu: 0)}
        ..scheduledByOwner = {
          'owner-a': _daily(1, perDay: 10),
          'owner-b': [(deckId: 1, due: DateTime.utc(2026, 8, 6, 12))],
        }
        ..smallOwners.add('owner-b');
      final store = LocalReviewStore();
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => now,
        beforeSessionLoad: () => store.activateOwner(api.currentUser!.id),
        afterSignOut: store.releaseOwner,
      );
      addTearDown(controller.dispose);

      final held = (answer: Completer<void>(), deliver: Completer<void>());
      api.nextHeldRead = held;
      api.signInAs('owner-a');
      await _until(
        () => api.dueDatesEntered && controller.state.current != null,
      );
      // A's slow read is answered while B holds the API session.
      api.signInAs('owner-b');
      await _until(
        () => store.isActiveOwner('owner-b') && !controller.state.loading,
      );
      held.answer.complete();
      await pumpEventQueue();
      // Back on A, whose own fresh read finishes first.
      api.signInAs('owner-a');
      await _until(
        () =>
            store.isActiveOwner('owner-a') &&
            controller.state.catchUp.upcomingDue.isNotEmpty,
      );
      expect(controller.state.catchUp.upcomingDue, hasLength(300));
      // The stale read lands now, with B's rows, while A's scope is active.
      held.deliver.complete();
      await pumpEventQueue();
      await controller.refresh();
      await pumpEventQueue();
      expect(controller.state.catchUp.upcomingDue, hasLength(300));
      expect(api.deckDueDateReads, 2);
    });

    test('a read cut short by sign-out is not kept for the day', () async {
      final now = DateTime.utc(2026, 8, 5, 12);
      final api = _TwoAccountsApi(_catchUpQueue(61))
        ..deckCounts = {1: (due: 61, neu: 0)}
        ..scheduledByOwner = {'owner-a': _daily(1, perDay: 10)};
      final store = LocalReviewStore();
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => now,
        beforeSessionLoad: () => store.activateOwner(api.currentUser!.id),
        afterSignOut: store.releaseOwner,
      );
      addTearDown(controller.dispose);

      final held = (answer: Completer<void>(), deliver: Completer<void>());
      api.nextHeldRead = held;
      api.signInAs('owner-a');
      await _until(
        () => api.dueDatesEntered && controller.state.current != null,
      );
      // The server session goes first, so the held read comes back empty;
      // it finishes before the signed-out event reaches the controller.
      api.beforeSignedOutEvent = () async {
        held.answer.complete();
        held.deliver.complete();
        await pumpEventQueue();
      };
      await controller.signOut();
      await _until(
        () => api.currentUser == null && store.activeOwnerScope == null,
      );

      api.signInAs('owner-a');
      await _until(
        () =>
            store.isActiveOwner('owner-a') &&
            controller.state.catchUp.upcomingDue.isNotEmpty,
      );
      expect(controller.state.catchUp.upcomingDue, hasLength(300));
      expect(api.deckDueDateReads, 2);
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

    testWidgets(
      'Keep going takes another due batch locally after today’s cap',
      (tester) async {
        final store = LocalReviewStore();
        await store.saveCatchUpState(
          const CatchUpLocalState(
            mode: CatchUpMode.active,
            dayKey: '2026-08-05',
            completedToday: 20,
          ),
        );
        final api = FakeRecallApi([
          ..._catchUpQueue(61),
          testCard(id: 99, state: 0),
        ])..failApplyReview = true;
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
        expect(
          controller.state.queue.map((c) => c.id),
          List.generate(20, (i) => 1060 - i),
        );
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.catchUp.completedToday, 20);
        expect((await store.loadCatchUpState()).mode, CatchUpMode.active);
        for (final left in [41, 21, 1, 0]) {
          for (final card in controller.state.queue) {
            expect(card.isNew, isFalse);
            expect(
              card.id,
              1060 - (controller.state.catchUp.completedToday - 20),
            );
            controller.flip();
            await controller.rate(Rating.good);
          }
          await tester.pumpAndSettle();
          expect(controller.state.catchUp.dueCount, left);
          expect(controller.state.reviewedToday, 61 - left);
          if (left == 0) break;
          expect(controller.state.catchUp.completedToday, 81 - left);
          expect((await store.loadCatchUpState()).completedToday, 81 - left);
          expect(
            controller.state.catchUp.daysToClear(controller.clock()),
            (left / 20).ceil(),
          );
          expect(await store.outbox(), isNotEmpty);
          await tester.tap(find.text('Keep going'));
          await tester.pumpAndSettle();
          expect(controller.canUndo, isFalse);
        }
        expect(find.text('All caught up'), findsOneWidget);
        expect(find.text('Keep going'), findsNothing);
        expect(api.aheadFetches, 0);
      },
    );

    test(
      'reloading an extra batch restores the cap and rejects a stale tap',
      () async {
        final store = LocalReviewStore();
        await store.saveCatchUpState(
          const CatchUpLocalState(
            mode: CatchUpMode.active,
            dayKey: '2026-08-05',
            completedToday: 20,
          ),
        );
        final api = FakeRecallApi(_catchUpQueue(61))..failApplyReview = true;
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: store,
          clock: () => DateTime.utc(2026, 8, 5, 12),
        );
        addTearDown(controller.dispose);
        await controller.load();
        final old = controller.state.catchUp;
        controller.continueCatchUp(old);
        controller.flip();
        await controller.rate(Rating.good);
        await controller.refresh();
        controller.continueCatchUp(old);
        expect(controller.state.isDone, isTrue);
        expect(controller.state.catchUp.isActive, isTrue);
        expect(controller.state.catchUp.completedToday, 21);
        controller.continueCatchUp(controller.state.catchUp);
        expect(controller.state.current!.id, 1059);
      },
    );

    test('a finished plan tap cannot follow an account switch', () async {
      final store = LocalReviewStore();
      final api = _TwoAccountsApi(_catchUpQueue(61))
        ..smallOwners.add('owner-b');
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => DateTime.utc(2026, 8, 5, 12),
        beforeSessionLoad: () async {
          await store.activateOwner(api.currentUser!.id);
          if (store.isActiveOwner('owner-a')) {
            await store.saveCatchUpState(
              const CatchUpLocalState(
                mode: CatchUpMode.active,
                dayKey: '2026-08-05',
                completedToday: 20,
              ),
            );
          }
        },
        afterSignOut: store.releaseOwner,
      );
      addTearDown(controller.dispose);
      api.signInAs('owner-a');
      await _until(
        () => controller.state.isDone && controller.state.catchUp.isActive,
      );
      final old = controller.state.catchUp;
      api.signInAs('owner-b');
      controller.continueCatchUp(old);
      expect(controller.state.current, isNull);
      await _until(
        () => store.isActiveOwner('owner-b') && !controller.state.loading,
      );
      controller.continueCatchUp(old);
      expect(controller.state.current, isNull);
    });

    test(
      'ordinary Keep going still fetches ahead and tops up with new cards',
      () async {
        final api = FakeRecallApi([
          testCard(
            id: 1,
            state: 2,
            due: DateTime.now().toUtc().add(const Duration(hours: 4)),
          ),
          testCard(id: 2),
        ]);
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: LocalReviewStore(),
        );
        addTearDown(controller.dispose);
        await controller.load();
        await controller.keepGoing();
        expect(api.aheadFetches, 1);
        expect(controller.state.queue.map((card) => card.id), [1, 2]);
      },
    );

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

    test('failed refresh at the cap retains the next waiting batch', () async {
      final api = FakeRecallApi(_catchUpQueue(81))..failApplyReview = true;
      final controller = ReviewController(
        api: api,
        store: LocalReviewStore(),
        engine: FsrsEngine(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load();
      for (var i = 0; i < 20; i++) {
        controller.flip();
        await controller.rate(Rating.good);
      }
      api.beforeQueue = () async => throw StateError('offline');
      await controller.refresh();
      expect(controller.state.offline, isTrue);
      expect(controller.state.catchUp.dueCount, 61);
      controller.continueCatchUp(controller.state.catchUp);
      expect(controller.state.current?.id, 1060);
      expect(controller.state.queue, hasLength(20));
    });

    testWidgets('a small selected deck retains the active plan exit', (
      tester,
    ) async {
      final store = LocalReviewStore();
      await store.saveCatchUpState(
        const CatchUpLocalState(
          mode: CatchUpMode.active,
          dayKey: '2026-08-05',
          deckStream: 'all',
        ),
      );
      final controller = ReviewController(
        api: FakeRecallApi(_catchUpQueue(21)),
        store: store,
        engine: FsrsEngine(),
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      addTearDown(controller.dispose);
      await controller.load(deckId: 1);
      controller.flip();
      await controller.rate(Rating.good);
      expect(controller.state.catchUp.dueCount, 20);
      expect(controller.state.catchUp.isActive, isTrue);
      await _pumpStudy(tester, controller);
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Session options'));
      await tester.pumpAndSettle();
      expect(find.text('Review all due cards'), findsOneWidget);
      await tester.tap(find.text('Review all due cards'));
      await tester.pumpAndSettle();
      expect(controller.state.catchUp.isDismissed, isTrue);
    });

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
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Session options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review all due cards'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Session options'));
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
      expect(controller.state.catchUp.daysToClear(controller.clock()), 4);
      expect(find.textContaining('clears it by'), findsNothing);
      expect(controller.state.current!.id, 1081);
      expect(find.byKey(const Key('recall_study_card')), findsOneWidget);
      expect(find.text('Show answer'), findsOneWidget);
    });
  });
}

/// [perDay] scheduled cards of [deckId] coming due at 09:00 São Paulo on
/// each of the 30 days after 5 Aug.
List<({int deckId, DateTime due})> _daily(int deckId, {required int perDay}) =>
    [
      for (var day = 1; day <= 30; day++)
        for (var i = 0; i < perDay; i++)
          (deckId: deckId, due: DateTime.utc(2026, 8, 5 + day, 12)),
    ];

Future<void> _pumpStudy(
  WidgetTester tester,
  ReviewController controller,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildHouseTheme(),
      home: Scaffold(body: StudyScreen(controller: controller)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Invented catch-up session did not settle');
}

/// Two invented accounts on one fake server. Like the server, the due-date
/// read answers for whichever account holds the API session when it answers.
class _TwoAccountsApi extends FakeRecallApi {
  _TwoAccountsApi(super.queue);

  final _authStates = StreamController<AuthState>.broadcast();
  Map<String, List<({int deckId, DateTime due})>> scheduledByOwner = {};

  /// Accounts with nothing waiting, so their own load reads no due dates.
  final Set<String> smallOwners = {};

  /// Holds the next read twice: once [answer] completes it takes the rows of
  /// the account holding the session then; [deliver] hands them back.
  ({Completer<void> answer, Completer<void> deliver})? nextHeldRead;
  bool dueDatesEntered = false;
  Future<void> Function()? beforeSignedOutEvent;

  @override
  Stream<AuthState> get onAuthStateChange => _authStates.stream;

  void signInAs(String ownerId) {
    user = testUser(ownerId);
    _authStates.add(const AuthState(AuthChangeEvent.signedIn, null));
  }

  @override
  Future<void> signOut() async {
    user = null;
    await beforeSignedOutEvent?.call();
    _authStates.add(const AuthState(AuthChangeEvent.signedOut, null));
  }

  bool get _small => smallOwners.contains(user?.id);

  @override
  Future<List<ReviewCard>> fetchQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    int newLimit = 20,
    NewOrder order = NewOrder.oldestFirst,
    Set<int> excludeCardIds = const {},
  }) async => _small
      ? const []
      : super.fetchQueue(
          deckId: deckId,
          includedDeckIds: includedDeckIds,
          newLimit: newLimit,
          order: order,
          excludeCardIds: excludeCardIds,
        );

  @override
  Future<Map<int, ({int due, int neu})>> fetchDeckCounts() async =>
      _small ? const {} : super.fetchDeckCounts();

  @override
  Future<List<({int deckId, DateTime due})>> fetchDeckDueDates({
    required Set<int> includedDeckIds,
    Set<int> excludeCardIds = const {},
    bool Function()? stopped,
  }) async {
    deckDueDateReads++;
    dueDatesEntered = true;
    final held = nextHeldRead;
    nextHeldRead = null;
    if (held != null) await held.answer.future;
    final rows = [
      for (final row in scheduledByOwner[user?.id] ?? const <Never>[])
        if (includedDeckIds.contains(row.deckId)) row,
    ];
    if (held != null) await held.deliver.future;
    return rows;
  }
}

List<ReviewCard> _catchUpQueue(
  int count, {
  int deckId = 1,
  int firstId = 1000,
}) {
  final now = DateTime.utc(2026, 8, 5, 12);
  return [
    for (var i = 0; i < count; i++)
      testCard(
        id: firstId + i,
        deckId: deckId,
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
