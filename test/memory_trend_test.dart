import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/domain/memory_trend.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';

// Invented histories only.
final _now = DateTime.utc(2026, 12, 22, 21);

ReviewLogEntry _entry(DateTime at, int rating, {int? card, int? after}) =>
    ReviewLogEntry(at: at, rating: rating, cardId: card, stateAfter: after);

/// [count] reviews on one day, [passed] of them remembered.
List<ReviewLogEntry> _day(int daysAgo, int count, int passed) => [
  for (var i = 0; i < count; i++)
    _entry(_now.subtract(Duration(days: daysAgo)), i < passed ? 3 : 1),
];

({int total, int passed}) _count(
  List<ReviewLogEntry> reviews, {
  DateTime? before,
}) {
  final seen = scheduledReviews(
    reviews,
    before: before ?? _now.add(const Duration(days: 1)),
  ).toList();
  return (total: seen.length, passed: seen.where((r) => r.remembered).length);
}

void main() {
  group('what counts as remembering', () {
    final at = _now.subtract(const Duration(days: 1));

    test('everything but Again', () {
      expect(_count([for (var r = 1; r <= 4; r++) _entry(at, r)]), (
        total: 4,
        passed: 3,
      ));
    });

    test('learning steps stay out, a real lapse counts', () {
      expect(
        _count([
          _entry(at, 3, after: 1), // learning
          _entry(at, 3, after: 2), // a card that was due
          _entry(at, 3, after: 3), // still relearning
          _entry(at, 1, after: 3), // a card that was due, forgotten
        ]),
        (total: 2, passed: 1),
      );
    });

    test('85 remembered and 15 lapses are 85 of 100', () {
      expect(
        _count([
          for (var i = 0; i < 85; i++) _entry(at, 3, after: 2),
          for (var i = 0; i < 15; i++) _entry(at, 1, after: 3),
        ]),
        (total: 100, passed: 85),
      );
    });

    for (final (what, rating, after) in [
      ('another Again', 1, 3),
      ('the press that brings it back', 3, 2),
    ]) {
      test('$what during relearning is not a second try', () {
        expect(
          _count([
            _entry(at.subtract(const Duration(days: 2)), 3, card: 7, after: 2),
            _entry(at, 1, card: 7, after: 3),
            _entry(_now, rating, card: 7, after: after),
          ]),
          (total: 2, passed: 1),
        );
      });
    }

    test('rows from before cards kept their state still count', () {
      // Their card can be gone too; unrelated rows are never linked.
      expect(_count([_entry(at, 1, after: 3), _entry(_now, 3, after: 2)]), (
        total: 2,
        passed: 1,
      ));
      expect(_count([_entry(at, 1), _entry(at, 3)]), (total: 2, passed: 1));
    });

    test('order does not matter, and a clock running ahead is left out', () {
      final log = [
        for (var id = 0; id < 5000; id++) ...[
          _entry(DateTime.utc(2026, 8), 3, card: id, after: 2),
          _entry(at, id.isEven ? 1 : 3, card: id, after: id.isEven ? 3 : 2),
          _entry(_now, 3, card: id, after: 2),
          _entry(_now.add(const Duration(days: 2)), 1, card: id),
        ],
      ]..shuffle(Random(22));
      // After a lapse, today's press only brings the card back.
      expect(_count(log), (total: 12500, passed: 10000));
    });
  });

  group('of every 100', () {
    for (final (passed, total, percent) in const [
      (0, 200, 0),
      (1, 200, 1),
      (57, 200, 29),
      (113, 200, 57),
      (112, 200, 56),
      (199, 200, 100),
      (200, 200, 100),
    ]) {
      test('$passed of $total is $percent', () {
        final point = MemoryPoint(day: _now, total: total, passed: passed);
        expect(point.ofHundred, percent);
        expect(point.rate, passed / total);
      });
    }

    test('too few cards is unknown, never zero', () {
      for (final total in [0, MemoryPoint.enough - 1]) {
        final point = MemoryPoint(day: _now, total: total, passed: 0);
        expect(point.rate, isNull);
        expect(point.ofHundred, isNull);
      }
    });
  });

  group('four weeks at a time', () {
    test('ends with today and starts 28 São Paulo days back', () {
      // Midnight in São Paulo, wherever the device is.
      final now = DateTime.utc(2026, 11, 2, 3);
      const tick = Duration(microseconds: 1);
      final start = now.subtract(const Duration(days: 27));
      final end = now.add(const Duration(days: 1));
      final trend = MemoryTrend.of([
        _entry(start.subtract(tick), 1),
        _entry(start, 3),
        _entry(end.subtract(tick), 3),
        _entry(end, 1),
      ], now: now);
      expect((trend.now.total, trend.now.passed), (2, 2));
      // The one just before belongs to the weeks before.
      final earlier = trend.points[trend.points.length - 2];
      expect((earlier.total, earlier.passed), (2, 1));
    });

    test('the same instant lands in the same week from any time zone', () {
      final east = DateTime.parse('2026-12-23T04:30:00+14:00');
      final west = DateTime.parse('2026-12-22T04:30:00-10:00');
      expect(east.isAtSameMomentAs(west), isTrue);
      final trend = MemoryTrend.of([
        _entry(east.toLocal(), 3),
        _entry(west.toLocal(), 1),
      ], now: _now);
      expect((trend.now.total, trend.now.passed), (2, 1));
    });

    test('each week moves the window by seven days', () {
      final trend = MemoryTrend.of(_day(30, 40, 30), now: _now);
      expect(trend.points, hasLength(MemoryTrend.weeks));
      expect(trend.now.total, 0);
      // 30 days ago is inside the windows that end 1 to 4 weeks back.
      expect([for (final point in trend.points.reversed) point.total].take(6), [
        0,
        40,
        40,
        40,
        40,
        0,
      ]);
      for (var i = 1; i < trend.points.length; i++) {
        expect(
          trend.points[i].day.difference(trend.points[i - 1].day),
          const Duration(days: 7),
        );
      }
    });

    test('no history is no answer', () {
      final trend = MemoryTrend.of(const [], now: _now);
      expect(trend.now.rate, isNull);
      expect(trend.before.rate, isNull);
      expect(trend.direction, MemoryDirection.unknown);
    });
  });

  group('more or less than before', () {
    MemoryDirection direction(int before, int now, {int cards = 400}) =>
        MemoryTrend.of([
          ..._day(150, cards, before * cards ~/ 100),
          ..._day(3, cards, now * cards ~/ 100),
        ], now: _now).direction;

    test('a clear change is named', () {
      expect(direction(82, 90), MemoryDirection.more);
      expect(direction(90, 82), MemoryDirection.less);
    });

    test('a point either way is the same', () {
      expect(direction(89, 90), MemoryDirection.same);
      expect(direction(90, 89), MemoryDirection.same);
    });

    test('a change that luck explains is the same', () {
      expect(direction(80, 85, cards: 20), MemoryDirection.same);
      expect(direction(80, 85, cards: 2000), MemoryDirection.more);
    });

    test('compares with the start of the line', () {
      final trend = MemoryTrend.of([
        ..._day(140, 100, 70),
        ..._day(60, 100, 90),
        ..._day(2, 100, 90),
      ], now: _now);
      expect(trend.before.ofHundred, 70);
      expect(
        trend.before,
        same(trend.points.firstWhere((point) => point.rate != null)),
      );
      expect(trend.before.day.month, DateTime.august);
    });

    test('never compares a review with itself', () {
      // Three weeks of history: every known point shares reviews with now.
      final trend = MemoryTrend.of(_day(20, 50, 45), now: _now);
      expect(trend.now.ofHundred, 90);
      expect(trend.before.rate, isNull);
      expect(trend.direction, MemoryDirection.unknown);
    });
  });
}
