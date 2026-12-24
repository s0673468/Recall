import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/application/stats_service.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';

void main() {
  test(
    'concept window includes its full first local day after autumn shift',
    () {
      final retention = StatsService.computeNodeRetention(
        reviewLog: [
          ReviewLogEntry(guid: 'note', at: DateTime(2026, 11, 1), rating: 3),
        ],
        noteTags: {'note': 'node::concept'},
        conceptNodes: [
          const ConceptNodeInfo(
            nodeId: 'concept',
            title: 'Concept',
            module: 'M0',
          ),
        ],
        now: DateTime(2026, 11, 2),
        window: 2,
        minReviews: 1,
      );
      expect(retention.coveredNodeCount, 1);
      expect(retention.ranked.single.reviews, 1);
    },
  );
}
