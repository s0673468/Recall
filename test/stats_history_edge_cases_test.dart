import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/stats_service.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/memory_trend.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';

import 'support/recall_test_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'an undone offline review never reaches statistics after sync',
    () async {
      SharedPreferences.setMockInitialValues({});
      final api = _ServerHistoryApi();
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      addTearDown(controller.dispose);
      await controller.load();
      api.beforeQueue = () async => throw StateError('synthetic offline');
      await controller.refresh();
      expect(controller.state.offline, isTrue);
      controller.flip();
      await controller.rate(Rating.good);
      expect(controller.canUndo, isTrue);
      await controller.undo();
      await controller.syncPending();

      final log = await StatsService(api).loadReviewLog(refresh: true);
      expect(api.server.reviewLog, isEmpty);
      expect(MemoryTrend.of(log, now: DateTime.now()).now.total, 0);
    },
  );
}

class _ServerHistoryApi extends FakeRecallApi {
  _ServerHistoryApi() : super([testCard(front: '', back: '')]);

  @override
  Future<List<ReviewLogEntry>> fetchReviewLog({int days = 190}) async => [
    for (final row in server.reviewLog)
      ReviewLogEntry(
        cardId: row['card_id'] as int,
        at: DateTime.parse(row['rating_at'] as String).toLocal(),
        rating: row['rating'] as int,
      ),
  ];
}
