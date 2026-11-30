import 'dart:math';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/rating_bar.dart';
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
        final announced = rating == Rating.good
            ? 'Good, next in 3 days'
            : label;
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
      expect(find.text('3d'), findsOneWidget);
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

      for (final (rating, label) in _ratings) {
        final announced = rating == Rating.again
            ? 'Again, next in 1 minute'
            : label;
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

  testWidgets('short intervals fit at 320 dp and double text size', (
    tester,
  ) async {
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
      final text = tester.getRect(find.text(interval));
      expect(button.width, greaterThanOrEqualTo(48));
      expect(button.height, greaterThanOrEqualTo(48));
      expect(button.contains(text.topLeft), isTrue);
      expect(button.contains(text.bottomRight), isTrue);
      expect(text.height, lessThan(40));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an unavailable scheduler preview leaves the interval lines empty',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.utc(2026, 10, 24, 12);
      final store = LocalReviewStore();
      final controller = ReviewController(
        api: FakeRecallApi([
          testCard(
            state: 2,
            stability: 5,
            due: now,
            lastReview: now.subtract(const Duration(days: 5)),
          ),
        ]),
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
      expect(await store.outbox(), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (rating, label) in _ratings) {
    testWidgets(
      'generated previews for $label match applied FSRS without writes',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final now = DateTime.utc(2026, 10, 24, 12);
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
        final controller = ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: store,
          clock: () => now,
        );
        addTearDown(controller.dispose);
        await controller.load();
        api.beforeQueue = () async =>
            throw StateError('Synthetic offline fetch');
        await controller.refresh();

        final surface = MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(
            body: StudyScreen(controller: controller, nativeIos: false),
          ),
        );
        final ratedCards = <int>{};
        for (var i = 0; i < cards.length; i++) {
          final card = controller.state.current!;
          ratedCards.add(card.id);
          final reviews = await store.outbox();
          final flags = await store.flagOutbox();
          final cardData = card.toJson();
          controller.flip();
          final counts = _counts(controller.state);
          await tester.pumpWidget(surface);
          final bar = tester.widget<RatingBar>(find.byType(RatingBar));
          final shown = bar.intervals[rating]!;
          expect(bar.intervals.keys, unorderedEquals(Rating.values));
          final button = find.widgetWithText(FilledButton, label);
          expect(
            find.descendant(
              of: button,
              matching: find.text(HouseFormat.duration(shown)),
            ),
            findsOneWidget,
          );
          expect(controller.state.current, same(card));
          expect(controller.state.current!.toJson(), cardData);
          expect(_counts(controller.state), counts);
          expect(await store.outbox(), reviews);
          expect(await store.flagOutbox(), flags);

          await tester.tap(button);
          await tester.pumpAndSettle();
          final entry = (await store.outbox()).last;
          expect(entry['card_id'], card.id);
          expect(entry['rating'], rating.value);
          expect(entry['last_review'], now.toIso8601String());
          expect(
            DateTime.parse(entry['due'] as String).difference(now),
            shown,
            reason: 'card ${card.id}, state ${card.state}',
          );
        }
        expect(ratedCards, unorderedEquals(cards.map((card) => card.id)));
        expect(controller.state.isDone, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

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
