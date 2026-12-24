import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart'
    show DeckRow;
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';

import 'support/recall_test_harness.dart';

void main() {
  for (final restart in [false, true]) {
    for (final mode in ['ordinary', 'active', 'paused', 'bonus', 'finished']) {
      testWidgets('$mode timed return (offline restart: $restart)', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final start = DateTime.utc(2026, 10, 24, 12);
        final base = tester.binding.clock.now();
        DateTime now() =>
            start.add(tester.binding.clock.now().difference(base));
        final plan = mode == 'active' || mode == 'paused';
        final retry = testCard(
          id: 1,
          state: 2,
          stability: 4,
          difficulty: 5,
          reps: 4,
          due: plan || mode == 'bonus'
              ? start.add(const Duration(hours: 1))
              : start,
          lastReview: start.subtract(const Duration(days: 3)),
          contentRevalidationPending: plan,
        );
        final api = FakeRecallApi([
          if (mode != 'bonus') retry,
          for (
            int i = 0;
            i <
                (plan
                    ? 61
                    : mode == 'ordinary'
                    ? 2
                    : 0);
            i++
          )
            testCard(
              id: i + 2,
              state: 2,
              stability: 5,
              difficulty: 4,
              reps: 3,
              due: start.subtract(const Duration(days: 1)),
              lastReview: start.subtract(const Duration(days: 5)),
            ),
        ]);
        Future<ReviewController> open() async {
          final c = ReviewController(
            api: api,
            engine: FsrsEngine(),
            store: LocalReviewStore(),
            clock: now,
          );
          c.addListener(() {});
          await c.load();
          return c;
        }

        var c = await open();
        if (mode == 'bonus') {
          api.queue.add(retry);
          api.server.seed(retry);
          await c.keepGoing();
        }
        expect(c.state.current?.id, 1);
        if (restart) api.failApplyReview = true;
        Future<void> rate(Rating rating) async {
          c.flip();
          await c.rate(rating);
          await c.syncPending();
        }

        final due = c.engine.review(retry, Rating.again, now: now()).due;
        await rate(Rating.again);
        if (mode == 'paused') {
          for (int i = 0; i < 20; i++) {
            await rate(Rating.good);
          }
          expect(c.state.isDone, isTrue);
        }
        if (restart) {
          expect(await c.store.outbox(), isNotEmpty);
          c.dispose();
          api.beforeQueue = () async =>
              throw StateError('Invented offline restart');
          c = await open();
          expect(c.state.offline, isTrue);
        }
        if (plan) expect(c.state.catchUp.isActive, isTrue);
        final current = c.state.current;
        if (mode == 'active' || mode == 'ordinary') {
          expect(current, isNotNull);
          c.flip();
        } else {
          expect(c.state.isDone, isTrue);
        }
        await tester.pump(
          due.difference(now()) - const Duration(milliseconds: 1),
        );
        expect(
          c.state.queue.skip(c.state.index).map((c) => c.id),
          isNot(contains(1)),
        );
        await tester.pump(const Duration(milliseconds: 1));
        if (current != null) {
          expect(c.state.current, same(current));
          expect(c.state.showBack, isTrue);
          expect(c.state.queue[c.state.index + 1].id, 1);
          await c.rate(Rating.good);
        }
        expect(c.state.current?.id, 1);
        expect(c.state.current?.due, due);
        expect(c.state.current?.reps, 5);
        expect(
          c.state.queue.skip(c.state.index).where((card) => card.id == 1),
          hasLength(1),
        );
        c.dispose();
      });
    }
  }

  testWidgets('offline Easy in deck B keeps deck A retry through restart', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final start = DateTime.utc(2026, 10, 24, 12);
    final base = tester.binding.clock.now();
    DateTime now() => start.add(tester.binding.clock.now().difference(base));
    final api = FakeRecallApi(
      [
        for (final id in [1, 2])
          testCard(
            id: id,
            deckId: id,
            state: 2,
            stability: 3,
            difficulty: 5,
            reps: 4,
            due: start,
            lastReview: start.subtract(const Duration(days: 3)),
          ),
      ],
      decks: const [
        DeckRow(deckId: 1, name: 'A'),
        DeckRow(deckId: 2, name: 'B'),
      ],
    );
    Future<ReviewController> open({int? deckId}) async {
      final c = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: now,
      );
      c.addListener(() {});
      await c.load(deckId: deckId);
      return c;
    }

    final c = await open(deckId: 2);
    await c.store.outbox();
    await c.selectDeck(null);
    await c.store.outbox();
    api.failApplyReview = true;
    api.beforeQueue = () async => throw StateError('Invented offline read');
    await c.load();
    expect(c.state.current?.id, 1);
    final due = c.engine.review(c.state.current!, Rating.again, now: now()).due;
    c.flip();
    await c.rate(Rating.again);
    await c.selectDeck(2);
    expect(await c.store.outbox(), hasLength(1));
    expect(c.state.current?.id, 2);
    c.flip();
    await c.rate(Rating.easy);
    expect(await c.store.outbox(), hasLength(2));
    c.dispose();
    final restarted = await open();
    expect(restarted.state.offline, isTrue);
    await tester.pump(due.difference(now()) - const Duration(milliseconds: 1));
    expect(restarted.state.isDone, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(restarted.state.current?.id, 1);
    expect(restarted.state.current?.due, due);
    expect(restarted.state.current?.reps, 5);
    expect(restarted.state.queue, hasLength(1));
    expect(await restarted.store.outbox(), hasLength(2));
    restarted.dispose();
  });

  for (final deck in <int?>[null, 1]) {
    for (final undo in [false, true]) {
      testWidgets(
        'offline switch from $deck after ${undo ? "Undo" : "a newer synced Easy"}',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final start = DateTime.utc(2026, 10, 24, 12);
          final base = tester.binding.clock.now();
          DateTime now() =>
              start.add(tester.binding.clock.now().difference(base));
          final original = testCard(
            id: 1,
            state: 2,
            stability: 3,
            difficulty: 5,
            reps: 4,
            due: start,
            lastReview: start.subtract(const Duration(days: 3)),
          );
          final api = FakeRecallApi([original]);
          final other = deck == null ? 1 : null;
          Future<ReviewController> open(int? scope) async {
            final c = ReviewController(
              api: api,
              engine: FsrsEngine(),
              store: LocalReviewStore(),
              clock: now,
            );
            c.addListener(() {});
            await c.load(deckId: scope);
            return c;
          }

          void disconnect() {
            api.failApplyReview = true;
            api.beforeQueue = () async =>
                throw StateError('Invented offline read');
          }

          final c = await open(other);
          if (undo) {
            await c.selectDeck(deck);
            disconnect();
            await c.load(deckId: deck);
            c.flip();
            await c.rate(Rating.easy);
            await c.undo();
            expect(c.state.current?.id, 1);
          } else {
            c.flip();
            await c.rate(Rating.again);
            await c.syncPending();
            final due = api.server.cards[1]!.due!;
            await tester.pump(due.difference(now()));
            expect(c.state.current?.reps, 5);
            // Another device graduates the retry. The due-only response
            // omits the card entirely, so no updated row can be copied.
            final easy = c.engine.review(
              c.state.current!,
              Rating.easy,
              now: now(),
            );
            api.server.cards[1]!.patch(api.reviewEntry(c.state.current!, easy));
            api.queue.clear();
            await c.selectDeck(deck);
            expect(c.state.isDone, isTrue);
            disconnect();
          }
          expect(await c.store.outbox(), isEmpty);
          c.dispose();
          final restarted = await open(other);
          expect(restarted.state.offline, isTrue);
          if (undo) {
            expect(restarted.state.current?.id, 1);
            expect(restarted.state.current?.reps, 4);
          } else {
            expect(restarted.state.isDone, isTrue);
            expect(restarted.state.current, isNull);
          }
          restarted.dispose();
        },
      );
    }
  }

  for (final (switchDeck, offline) in [
    (false, true),
    (false, false),
    (true, true),
    (true, false),
  ]) {
    testWidgets(
      switchDeck
          ? (offline
                ? 'pending deck retry wakes in All decks offline'
                : 'graduating in one deck clears the All decks retry offline')
          : offline
          ? 'pending Again wakes after offline restart'
          : 'Easy after Keep going removes the previous step from the offline snapshot',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final start = DateTime.utc(2026, 10, 24, 12);
        final base = tester.binding.clock.now();
        DateTime now() =>
            start.add(tester.binding.clock.now().difference(base));
        final api = FakeRecallApi([
          testCard(
            id: 1,
            state: 2,
            stability: 3,
            difficulty: 5,
            reps: 4,
            due: start,
            lastReview: start.subtract(const Duration(days: 3)),
          ),
        ]);
        Future<ReviewController> open({int? deckId}) async {
          final controller = ReviewController(
            api: api,
            engine: FsrsEngine(),
            store: LocalReviewStore(),
            clock: now,
          );
          controller.addListener(() {});
          await controller.load(deckId: deckId);
          return controller;
        }

        void disconnect() {
          api.failApplyReview = true;
          api.beforeQueue = () async =>
              throw StateError('Invented offline read');
        }

        var controller = await open(deckId: switchDeck && offline ? 1 : null);
        if (offline) disconnect();
        final due = controller.engine
            .review(controller.state.current!, Rating.again, now: now())
            .due;
        controller.flip();
        await controller.rate(Rating.again);
        await controller.syncPending();
        if (offline) {
          expect(await controller.store.outbox(), hasLength(1));
          controller.dispose();
          controller = await open();
          expect(controller.state.offline, isTrue);
        } else {
          if (switchDeck) {
            await controller.selectDeck(1);
          } else {
            await controller.keepGoing();
          }
        }
        await tester.pump(
          due.difference(now()) - const Duration(milliseconds: 1),
        );
        expect(controller.state.isDone, isTrue);
        await tester.pump(const Duration(milliseconds: 1));
        expect(controller.state.current?.reps, 5);
        expect(controller.state.current?.due, due);
        if (offline) {
          controller.dispose();
          controller = await open();
          expect(controller.state.current?.due, due);
          expect(await controller.store.outbox(), hasLength(1));
          expect(api.server.reviewLog, isEmpty);
        } else {
          controller.flip();
          await controller.rate(Rating.easy);
          await controller.syncPending();
          expect(api.server.cards[1]!.reps, 6);
          expect(api.server.cards[1]!.state, 2);
          controller.dispose();
          disconnect();
          controller = await open();
          expect(controller.state.offline, isTrue);
          expect(controller.state.isDone, isTrue);
        }
        controller.dispose();
      },
    );
  }

  for (final extra in [false, true]) {
    for (final rating in [Rating.again, Rating.hard]) {
      testWidgets(
        '${rating.name} waits for the scheduled step (extra card: $extra)',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final start = DateTime.utc(2026, 10, 24, 12);
          final base = tester.binding.clock.now();
          DateTime now() =>
              start.add(tester.binding.clock.now().difference(base));
          final api = FakeRecallApi([
            testCard(
              id: 1,
              front: 'Which planet has the shortest year?',
              state: rating == Rating.again ? 2 : 1,
              stability: 3,
              difficulty: 5,
              reps: 4,
              due: start,
              lastReview: start.subtract(const Duration(days: 3)),
              contentRevalidationPending: true,
            ),
            if (extra)
              testCard(
                id: 2,
                front: 'Where is the Sea of Tranquility?',
                state: 2,
                stability: 5,
                difficulty: 4,
                reps: 3,
                due: start,
                lastReview: start.subtract(const Duration(days: 5)),
              ),
          ]);
          final controller = ReviewController(
            api: api,
            engine: FsrsEngine(),
            store: LocalReviewStore(),
            clock: now,
          );

          await controller.load();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildHouseTheme(),
              home: Scaffold(
                body: StudyScreen(controller: controller, nativeIos: false),
              ),
            ),
          );
          controller.flip();
          await controller.rate(rating);
          await controller.syncPending();
          final due = api.server.cards[1]!.due!;
          expect(due.isAfter(now()), isTrue);
          if (extra) {
            expect(controller.state.current?.id, 2);
            controller.flip();
            await controller.rate(Rating.easy);
            await controller.syncPending();
          }
          await tester.pumpAndSettle();
          expect(find.text('Done for today.'), findsOneWidget);
          if (extra) {
            api.queue.removeLast();
            await controller.refresh();
          } else if (rating == Rating.again) {
            await controller.keepGoing();
          }
          await tester.pumpAndSettle();
          expect(find.text('Done for today.'), findsOneWidget);
          await tester.pump(
            due.difference(now()) - const Duration(milliseconds: 1),
          );
          expect(controller.state.current, isNull);
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pumpAndSettle();
          expect(controller.state.current?.id, 1);
          expect(controller.state.current?.due, due);
          expect(controller.state.showBack, isFalse);
          await tester.pumpWidget(const SizedBox());
          controller.dispose();
        },
      );
    }
  }
}
