import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/recall_test_harness.dart';

// Run with ./tool/flutterw test --no-pub --concurrency=1 --reporter=expanded
// tool/review_state_read_benchmark.dart in both worktrees, using the same SDK.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final reviews in [0, 100, 1000]) {
    test('read Study state with $reviews saved reviews', () async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.utc(2026, 12, 2, 12);
      final api = FakeRecallApi([testCard()])
        ..reviewLog = [
          for (var i = 0; i < reviews; i++)
            ReviewLogEntry(id: i, cardId: i, rating: 3, at: now),
        ];
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => now,
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.reviewedToday, reviews);

      int sample(int reads) {
        var checksum = 0;
        final timer = Stopwatch()..start();
        for (var i = 0; i < reads; i++) {
          checksum += controller.state.reviewedToday;
        }
        timer.stop();
        expect(checksum, reads * reviews);
        return timer.elapsedMicroseconds;
      }

      sample(1000);
      final times = [for (var i = 0; i < 7; i++) sample(5000)]..sort();
      // ignore: avoid_print
      print(
        'BENCH reviews=$reviews reads=5000 median_us=${times[3]} samples_us=$times',
      );
    });
  }
}
