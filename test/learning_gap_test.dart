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

void main() {
  for (final offline in [true, false]) {
    testWidgets(
      offline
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
        Future<ReviewController> open() async {
          final controller = ReviewController(
            api: api,
            engine: FsrsEngine(),
            store: LocalReviewStore(),
            clock: now,
          );
          controller.addListener(() {});
          await controller.load();
          return controller;
        }

        void disconnect() {
          api.failApplyReview = true;
          api.beforeQueue = () async =>
              throw StateError('Invented offline read');
        }

        var controller = await open();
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
          await controller.keepGoing();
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
          expect(find.text('All caught up'), findsOneWidget);
          if (extra) {
            api.queue.removeLast();
            await controller.refresh();
          } else if (rating == Rating.again) {
            await controller.keepGoing();
          }
          await tester.pumpAndSettle();
          expect(find.text('All caught up'), findsOneWidget);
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
