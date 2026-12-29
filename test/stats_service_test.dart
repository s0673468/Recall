import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/application/stats_service.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';

ReviewLogEntry _review(String? guid, DateTime at, int rating) =>
    ReviewLogEntry(guid: guid, at: at, rating: rating);

ConceptNodeInfo _node(String id, {String? title, String module = 'M00'}) =>
    ConceptNodeInfo(nodeId: id, title: title ?? id, module: module);

void main() {
  group('computeNodeRetention', () {
    final now = DateTime(2026, 7, 20, 12);
    DateTime daysAgo(int n) => now.subtract(Duration(days: n));

    test("attributes a note's reviews to every node:: tag it carries", () {
      // g1 teaches two nodes; 4 reviews, 1 Again → both nodes see 4 rev / 1 again.
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          _review('g1', daysAgo(1), 1),
          _review('g1', daysAgo(1), 3),
          _review('g1', daysAgo(2), 3),
          _review('g1', daysAgo(2), 4),
        ],
        noteTags: {'g1': 'node::m00-a node::m01-b'},
        conceptNodes: [_node('m00-a'), _node('m01-b')],
        now: now,
      );
      expect(result.ranked.length, 2);
      expect(result.coveredNodeCount, 2);
      for (final n in result.ranked) {
        expect(n.reviews, 4);
        expect(n.againCount, 1);
        expect(n.againRate, closeTo(0.25, 1e-9));
      }
    });

    test('excludes the node::none sentinel entirely', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [for (var i = 0; i < 4; i++) _review('g1', daysAgo(1), 3)],
        noteTags: {'g1': 'node::none'},
        conceptNodes: const [],
        now: now,
      );
      expect(result.ranked, isEmpty);
      expect(result.coveredNodeCount, 0);
      expect(result.notEnoughData, 0);
    });

    test('ranks only nodes at/above the floor; the rest are notEnoughData', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          // ranked: 4 reviews.
          for (var i = 0; i < 4; i++) _review('g1', daysAgo(1), 3),
          // below floor: 3 reviews.
          for (var i = 0; i < 3; i++) _review('g2', daysAgo(1), 3),
        ],
        noteTags: {'g1': 'node::ranked', 'g2': 'node::thin'},
        conceptNodes: [_node('ranked'), _node('thin')],
        now: now,
        minReviews: 4,
      );
      expect(result.ranked.map((n) => n.nodeId), ['ranked']);
      expect(result.notEnoughData, 1);
      expect(result.coveredNodeCount, 2); // both had reviews this window
    });

    test('orders weakest (highest Again-rate) first', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          // weak: 2/4 again = 50%.
          _review('g1', daysAgo(1), 1),
          _review('g1', daysAgo(1), 1),
          _review('g1', daysAgo(1), 3),
          _review('g1', daysAgo(1), 3),
          // strong: 1/4 again = 25%.
          _review('g2', daysAgo(1), 1),
          _review('g2', daysAgo(1), 3),
          _review('g2', daysAgo(1), 3),
          _review('g2', daysAgo(1), 3),
        ],
        noteTags: {'g1': 'node::weak', 'g2': 'node::strong'},
        conceptNodes: [_node('weak'), _node('strong')],
        now: now,
      );
      expect(result.ranked.map((n) => n.nodeId), ['weak', 'strong']);
    });

    test('excludes reviews outside the window and with a null guid', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          _review('g1', daysAgo(20), 3), // outside 14d window
          _review(null, daysAgo(1), 1), // null guid → attributes to nothing
          for (var i = 0; i < 4; i++) _review('g1', daysAgo(1), 3),
        ],
        noteTags: {'g1': 'node::a'},
        conceptNodes: [_node('a')],
        now: now,
      );
      expect(result.ranked.single.reviews, 4);
    });

    test('counts from the first minute of the first study day to the last of '
        'today, in São Paulo', () {
      // 20 July there runs from 03:00 UTC to 03:00 UTC.
      final first = DateTime.utc(2026, 7, 7, 3);
      final end = DateTime.utc(2026, 7, 21, 3);
      const minute = Duration(minutes: 1);
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          _review('g1', first.subtract(minute), 1),
          _review('g1', first, 1),
          _review('g1', end.subtract(minute), 3),
          _review('g1', end, 1),
        ],
        noteTags: {'g1': 'node::a'},
        conceptNodes: [_node('a')],
        now: DateTime.utc(2026, 7, 20, 15),
        window: 14,
        minReviews: 1,
      );
      expect(result.ranked.single.reviews, 2);
      expect(result.ranked.single.againCount, 1);
    });

    test('excludes reviews on future local calendar days', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          _review('g1', now, 3),
          for (var i = 0; i < 4; i++)
            _review('g1', now.add(const Duration(days: 1)), 1),
        ],
        noteTags: {'g1': 'node::a'},
        conceptNodes: [_node('a')],
        now: now,
        minReviews: 1,
      );

      expect(result.ranked.single.reviews, 1);
      expect(result.ranked.single.againCount, 0);
    });

    test('a guid missing from the tags map contributes nothing', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          for (var i = 0; i < 4; i++) _review('untagged', daysAgo(1), 1),
        ],
        noteTags: const {}, // no tag mapping for this guid
        conceptNodes: const [],
        now: now,
      );
      expect(result.ranked, isEmpty);
      expect(result.coveredNodeCount, 0);
    });

    test('ignores tagged ids that are absent from the concept graph', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [for (var i = 0; i < 4; i++) _review('g1', daysAgo(1), 1)],
        noteTags: {'g1': 'node::m99-orphan'},
        conceptNodes: const [], // table empty / id absent
        now: now,
      );
      expect(result.ranked, isEmpty);
      expect(result.notEnoughData, 0);
      expect(result.coveredNodeCount, 0);
    });

    test('coverage counts only resolved graph nodes', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [for (var i = 0; i < 4; i++) _review('g1', daysAgo(1), 3)],
        noteTags: {'g1': 'node::known node::m99-orphan'},
        conceptNodes: [_node('known')],
        now: now,
      );

      expect(result.ranked.map((n) => n.nodeId), ['known']);
      expect(result.notEnoughData, 0);
      expect(result.coveredNodeCount, 1);
    });

    test('combines notes before ranking and counts only known nodes', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: [
          _review('first', daysAgo(1), 1),
          _review('second', daysAgo(1), 4),
        ],
        noteTags: {
          'first': 'node::b node::a node::rare node::unresolved',
          'second': 'node::a node::b node::unresolved',
        },
        conceptNodes: [_node('b'), _node('a'), _node('rare')],
        now: now,
        minReviews: 2,
      );
      expect(result.coveredNodeCount, 3);
      expect(result.notEnoughData, 1);
      expect(result.ranked.map((n) => (n.nodeId, n.reviews, n.againCount)), [
        ('a', 2, 1),
        ('b', 2, 1),
      ]);
    });

    test('empty inputs → empty result, no throw', () {
      final result = StatsService.computeNodeRetention(
        reviewLog: const [],
        noteTags: const {},
        conceptNodes: const [],
        now: now,
      );
      expect(result.ranked, isEmpty);
      expect(result.notEnoughData, 0);
      expect(result.coveredNodeCount, 0);
    });
  });
}
