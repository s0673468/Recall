import 'dart:async';
import 'dart:math';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating, defaultParameters;
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/rating_bar.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/recall_test_harness.dart';

const _ratings = [
  (Rating.again, 'Again'),
  (Rating.hard, 'Hard'),
  (Rating.good, 'Good'),
  (Rating.easy, 'Easy'),
];

void main() {
  testWidgets('each rating is an enabled semantic button that activates once', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final events = <Rating>[];
      await _pumpRatingBar(
        tester,
        events,
        intervals: const {Rating.good: Duration(days: 3)},
      );

      for (final (rating, label) in _ratings) {
        final announced = label;
        final node = tester.getSemantics(find.bySemanticsLabel(announced));
        final data = node.getSemanticsData();
        expect(data.label, announced);
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.flagsCollection.isEnabled, Tristate.isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        node.owner!.performAction(node.id, SemanticsAction.tap);
        await tester.pumpAndSettle();
        expect(events, [rating]);
        events.clear();

        await tester.tap(find.widgetWithText(FilledButton, label));
        await tester.pumpAndSettle();
        expect(events, [rating]);
        events.clear();
      }
      expect(find.text('3d'), findsNothing);
      expect(find.text(HouseFormat.missing), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('locked ratings announce disabled and reject activation', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final events = <Rating>[];
      await _pumpRatingBar(
        tester,
        events,
        enabled: false,
        intervals: const {Rating.again: Duration(minutes: 1)},
      );

      for (final (_, label) in _ratings) {
        final announced = label;
        final node = tester.getSemantics(find.bySemanticsLabel(announced));
        final data = node.getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.flagsCollection.isEnabled, Tristate.isFalse);
        expect(data.hasAction(SemanticsAction.tap), isFalse);
        node.owner!.performAction(node.id, SemanticsAction.tap);
        await tester.tap(find.widgetWithText(FilledButton, label));
        await tester.pumpAndSettle();
        expect(events, isEmpty);
      }
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'rating labels fit without intervals at 320 dp and double text size',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pumpRatingBar(
        tester,
        [],
        textScale: 2,
        intervals: const {
          Rating.again: Duration(minutes: 10),
          Rating.hard: Duration(days: 3),
          Rating.good: Duration(days: 8),
          Rating.easy: Duration(days: 60),
        },
      );
      for (final (label, interval) in [
        ('Again', '10m'),
        ('Hard', '3d'),
        ('Good', '8d'),
        ('Easy', '2mo'),
      ]) {
        final button = tester.getRect(find.widgetWithText(FilledButton, label));
        expect(button.width, greaterThanOrEqualTo(48));
        expect(button.height, greaterThanOrEqualTo(48));
        final text = tester.getRect(find.text(label));
        expect(button.contains(text.topLeft), isTrue);
        expect(button.contains(text.bottomRight), isTrue);
        expect(find.text(interval), findsNothing);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an unavailable scheduler preview leaves the interval lines empty',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.utc(2026, 10, 24, 12);
      final store = LocalReviewStore();
      final api = FakeRecallApi([
        testCard(
          state: 2,
          stability: 5,
          due: now,
          lastReview: now.subtract(const Duration(days: 5)),
        ),
      ])..failApplyReview = true;
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
        clock: () => now,
      );
      addTearDown(controller.dispose);
      await controller.load();
      controller.flip();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(
            body: StudyScreen(controller: controller, nativeIos: false),
          ),
        ),
      );
      expect(
        tester.widget<RatingBar>(find.byType(RatingBar)).intervals,
        isEmpty,
      );
      expect(find.text('Good'), findsOneWidget);
      final card = controller.state.current;
      await tester.tap(find.widgetWithText(FilledButton, 'Good'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.text(
          'Cannot rate this card. Its scheduling difficulty is missing.',
        ),
        findsOneWidget,
      );
      expect(controller.state.current, same(card));
      expect(controller.state.reviewedToday, 0);
      expect(await store.outbox(), isEmpty);

      // A corrected cloud row can be rated normally after a reload.
      api.server.cards[card!.id]!.difficulty = 5;
      await controller.refresh();
      controller.flip();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Good'));
      await tester.pumpAndSettle();
      expect((await store.outbox()).single['card_id'], card.id);
      expect(controller.state.reviewedToday, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('fetched FSRS settings refresh a revealed cached card', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.utc(2026, 10, 24, 12);
    final card = testCard(
      state: 2,
      stability: 17,
      difficulty: 8.2,
      due: now,
      lastReview: now.subtract(const Duration(days: 13)),
    );
    final api = _GatedFsrsApi([card]);
    final queue = Completer<void>();
    api.beforeQueue = () => queue.future;
    final store = LocalReviewStore();
    await store.saveSnapshot(decks: api.decks, queue: [card]);
    final controller = ReviewController(
      api: api,
      store: store,
      engine: FsrsEngine(),
      clock: () => now,
    );
    addTearDown(controller.dispose);
    final load = controller.load();
    await api.started.future;
    try {
      controller.flip();
      await tester.pumpWidget(_studySurface(controller));
      final current = controller.state.current;
      final bar = find.byType(RatingBar);
      final before = tester.widget<RatingBar>(bar).intervals[Rating.good];
      expect(before, isNotNull);
      final weights = [...defaultParameters];
      weights[8] = weights[8] / 2;
      api.settings.complete(FsrsSettings(parameters: weights));
      await tester.pump();
      final after = tester.widget<RatingBar>(bar).intervals[Rating.good];
      expect(after, isNot(before));
      expect(
        after,
        controller.engine
            .review(card, Rating.good, now: now)
            .due
            .difference(now),
      );
      expect(controller.state.current, same(current));
      expect(await store.outbox(), isEmpty);
    } finally {
      if (!api.settings.isCompleted) api.settings.complete(null);
      queue.complete();
      await load;
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final (rating, label) in _ratings) {
    testWidgets(
      'generated $label taps save the shown interval and tap time or refresh',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final now = DateTime.utc(2026, 10, 24, 12);
        var wallClock = now;
        final random = Random(2817);
        final cards = [
          for (var i = 0; i < 24; i++)
            testCard(
              id: i + 1,
              state: i % 4,
              stability: i % 4 == 0 ? null : 0.5 + random.nextDouble() * 180,
              difficulty: i % 4 == 0 ? null : 1 + random.nextDouble() * 9,
              lastReview: switch (i % 8) {
                0 || 4 => null,
                1 => now.subtract(const Duration(minutes: 2)),
                _ => now.subtract(Duration(days: 1 + random.nextInt(365))),
              },
              due: switch (i % 8) {
                0 || 4 => null,
                1 => now.subtract(const Duration(minutes: 1)),
                _ => now.subtract(Duration(days: random.nextInt(30))),
              },
              reps: i,
              lapses: i ~/ 4,
            ),
        ];
        final api = FakeRecallApi(cards)..failApplyReview = true;
        final store = LocalReviewStore();
        final prefs = RecallPrefsController(api: api);
        addTearDown(prefs.dispose);
        await prefs.load();
        await prefs.update(const RecallPrefs());
        Completer<void>? producerGate;
        var producerCalls = 0;
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: store,
          prefs: prefs,
          clock: () => wallClock,
          reviewProducer: (persist) async {
            producerCalls++;
            await producerGate!.future;
            await persist();
          },
        );
        addTearDown(controller.dispose);
        await controller.load();
        api.beforeQueue = () async =>
            throw StateError('Synthetic offline fetch');
        await controller.refresh();

        final surface = _studySurface(controller);
        final ratingBar = find.byType(RatingBar);
        final ratedCards = <int>{};
        var clockChangedAnInterval = false;
        var configChangedAnInterval = false;
        var refusedTaps = 0;
        var producerDelayChangedAnInterval = false;
        var crossedNearbyBoundaryDuringProducer = false;
        for (var i = 0; i < cards.length; i++) {
          // The artificial multi-day jumps can bring an earlier step back
          // ahead of the next fixture. Graduate it before testing the next tap.
          while (ratedCards.contains(controller.state.current?.id)) {
            final step = controller.state.current!;
            expect(step.isTimedStep, isTrue);
            expect(step.due!.isAfter(wallClock), isFalse);
            controller.flip();
            await controller.rate(Rating.easy);
            await tester.pumpAndSettle();
          }
          final card = controller.state.current!;
          ratedCards.add(card.id);
          final reviews = await store.outbox();
          final flags = await store.flagOutbox();
          final cardData = card.toJson();
          final lastReview = card.lastReview;
          final lead = Duration(seconds: 1 + random.nextInt(4));
          if (lastReview != null) {
            final elapsedDays = wallClock.difference(lastReview).inDays;
            wallClock = lastReview
                .add(Duration(days: elapsedDays + 1))
                .subtract(lead);
          }
          controller.flip();
          await tester.pumpWidget(surface);
          final beforeAdvance = tester.widget<RatingBar>(ratingBar).intervals;
          expect(beforeAdvance.keys, unorderedEquals(Rating.values));
          final advance = lead + Duration(seconds: 1 + random.nextInt(4));
          wallClock = wallClock.add(advance);
          final counts = _counts(controller.state);
          await tester.pump(advance);
          final afterAdvance = tester.widget<RatingBar>(ratingBar).intervals;
          clockChangedAnInterval |= _intervalsChanged(
            beforeAdvance,
            afterAdvance,
          );
          expect(afterAdvance, {
            for (final choice in Rating.values)
              choice: controller.engine
                  .review(card, choice, now: wallClock)
                  .due
                  .difference(wallClock),
          });
          expect(_counts(controller.state), counts);
          expect(await store.outbox(), reviews);
          expect(await store.flagOutbox(), flags);

          if (i % 3 != 0) {
            final retention = prefs.value.desiredRetention == 0.97
                ? 0.74
                : 0.97;
            await prefs.update(RecallPrefs(desiredRetention: retention));
            await tester.pump();
          }
          final painted = tester.widget<RatingBar>(ratingBar).intervals;
          configChangedAnInterval |= _intervalsChanged(afterAdvance, painted);
          var shown = painted[rating]!;
          final button = find.widgetWithText(FilledButton, label);
          expect(
            find.descendant(
              of: button,
              matching: find.text(HouseFormat.duration(shown)),
            ),
            findsNothing,
          );
          expect(controller.state.current, same(card));
          expect(controller.state.current!.toJson(), cardData);
          expect(_counts(controller.state), counts);
          expect(await store.outbox(), reviews);
          expect(await store.flagOutbox(), flags);

          // Correct the wall clock without advancing the timer or repainting
          // the buttons. In some cases the controller refreshes its cache
          // first, but the tap still belongs to the choices actually painted.
          if (lastReview != null) {
            wallClock = switch (i % 3) {
              0 => wallClock,
              1 => wallClock.add(Duration(days: 1 + random.nextInt(7))),
              _ => wallClock.subtract(advance),
            };
            if (i.isEven) controller.refreshRatingPreview();
          }
          var tapAt = wallClock;
          var outcome = controller.engine.review(card, rating, now: tapAt);
          final previousProducerCalls = producerCalls;
          Future<void> activateRating() async {
            if (i.isEven) {
              await tester.sendKeyEvent(switch (rating) {
                Rating.again => LogicalKeyboardKey.digit1,
                Rating.hard => LogicalKeyboardKey.digit2,
                Rating.good => LogicalKeyboardKey.digit3,
                Rating.easy => LogicalKeyboardKey.digit4,
              });
            } else {
              await tester.tap(button);
            }
          }

          producerGate = Completer<void>();
          final reviewsAtTap = await store.outbox();
          final flagsAtTap = await store.flagOutbox();
          final cardAtTap = controller.state.current!;
          final cardDataAtTap = cardAtTap.toJson();
          final countsAtTap = _counts(controller.state);
          await activateRating();
          if (outcome.due.difference(tapAt) != shown) {
            Future<void> expectTapStateUnchanged() async {
              expect(controller.state.current, same(cardAtTap));
              expect(controller.state.current!.toJson(), cardDataAtTap);
              expect(
                _counts(controller.state),
                countsAtTap,
                reason: 'Refusing a stale rating must preserve study counts.',
              );
              expect(await store.outbox(), reviewsAtTap);
              expect(await store.flagOutbox(), flagsAtTap);
            }

            refusedTaps++;
            expect(producerCalls, previousProducerCalls);
            await expectTapStateUnchanged();
            await tester.pump();
            await expectTapStateUnchanged();
            final notice = find.text(
              ReviewController.ratingIntervalsChangedNotice,
            );
            expect(notice, findsOneWidget);
            final semantics = tester.ensureSemantics();
            await tester.pump();
            expect(
              tester
                  .getSemantics(notice)
                  .getSemanticsData()
                  .flagsCollection
                  .isLiveRegion,
              isTrue,
            );
            semantics.dispose();
            final refreshed = tester.widget<RatingBar>(ratingBar).intervals;
            expect(refreshed, {
              for (final choice in Rating.values)
                choice: controller.engine
                    .review(card, choice, now: tapAt)
                    .due
                    .difference(tapAt),
            });

            shown = refreshed[rating]!;
            tapAt = wallClock;
            outcome = controller.engine.review(card, rating, now: tapAt);
            await activateRating();
          }

          expect(producerCalls, previousProducerCalls + 1);
          expect(await store.outbox(), reviews);
          expect(await store.flagOutbox(), flags);
          // Model the Android producer call returning after a day boundary.
          // The app may repaint while it waits, but must save the earlier tap.
          wallClock = tapAt.add(Duration(days: 1 + random.nextInt(7)));
          if (lastReview != null) {
            final nextBoundary = lastReview.add(
              Duration(days: tapAt.difference(lastReview).inDays + 1),
            );
            if (nextBoundary.difference(tapAt) <= const Duration(seconds: 5)) {
              wallClock = nextBoundary.add(
                Duration(seconds: 1 + random.nextInt(4)),
              );
              crossedNearbyBoundaryDuringProducer = true;
            }
          }
          producerDelayChangedAnInterval |=
              controller.engine
                  .review(card, rating, now: wallClock)
                  .due
                  .difference(wallClock) !=
              shown;
          await tester.pump();
          expect(controller.state.current, same(card));
          expect(controller.state.current!.toJson(), cardData);
          expect(await store.outbox(), reviews);
          producerGate.complete();
          await tester.pumpAndSettle();

          final outbox = await store.outbox();
          expect(outbox, hasLength(reviews.length + 1));
          final entry = outbox.last;
          final expected = api.reviewEntry(card, outcome);
          for (final key in expected.keys.where((key) => key != 'elapsed_ms')) {
            expect(entry[key], expected[key], reason: 'card ${card.id}, $key');
          }
          expect(entry['last_review'], tapAt.toIso8601String());
          expect(
            DateTime.parse(entry['due'] as String).difference(tapAt),
            shown,
          );
        }
        expect(clockChangedAnInterval, isTrue);
        expect(configChangedAnInterval, isTrue);
        expect(crossedNearbyBoundaryDuringProducer, isTrue);
        // Again stays the same length across elapsed-day buckets. For the
        // other ratings the generated inputs must exercise a changed interval.
        if (rating != Rating.again) {
          expect(refusedTaps, greaterThan(0));
          expect(producerDelayChangedAnInterval, isTrue);
        }
        expect(ratedCards, unorderedEquals(cards.map((card) => card.id)));
        // The simulated multi-day producer delays can make timed steps due again.
        final retries = controller.state.queue.skip(controller.state.index);
        final latest = {
          for (final entry in await store.outbox()) entry['card_id']: entry,
        };
        final expectedRetries = latest.values.where(
          (entry) =>
              (entry['state'] == 1 || entry['state'] == 3) &&
              !DateTime.parse(entry['due'] as String).isAfter(wallClock),
        );
        expect(
          retries.map((card) => card.id),
          unorderedEquals(expectedRetries.map((entry) => entry['card_id'])),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

class _GatedFsrsApi extends FakeRecallApi {
  _GatedFsrsApi(super.queue);

  final started = Completer<void>();
  final settings = Completer<FsrsSettings?>();

  @override
  Future<FsrsSettings?> fetchFsrsSettings() {
    started.complete();
    return settings.future;
  }
}

Widget _studySurface(ReviewController controller) => MaterialApp(
  theme: buildHouseTheme(),
  home: Scaffold(body: StudyScreen(controller: controller, nativeIos: false)),
);

bool _intervalsChanged(
  Map<Rating, Duration> before,
  Map<Rating, Duration> after,
) => Rating.values.any((rating) => before[rating] != after[rating]);

Object _counts(ReviewState state) => (
  state.dueRemaining,
  state.newRemaining,
  state.globalDueCount,
  state.reviewedToday,
  state.reviewedThisSession,
  state.pendingSync,
);

Future<void> _pumpRatingBar(
  WidgetTester tester,
  List<Rating> events, {
  bool enabled = true,
  double textScale = 1,
  Map<Rating, Duration> intervals = const {},
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildHouseTheme(),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: RatingBar(
          onRate: events.add,
          enabled: enabled,
          intervals: intervals,
        ),
      ),
    ),
  ),
);
