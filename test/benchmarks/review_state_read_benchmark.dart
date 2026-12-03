import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/recall_test_harness.dart';

// Run with ./tool/flutterw test --no-pub --concurrency=1 --reporter=expanded
// test/benchmarks/review_state_read_benchmark.dart in both worktrees, using the same SDK.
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
      // Alternate real instants in the same study day on repeated UI reads.
      final instants = [
        for (var i = 0; i < 64; i++) now.add(Duration(seconds: i)),
      ];
      var tick = 0;
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => instants[(tick++) % instants.length],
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

      sample(5000);
      sample(5000);
      final times = [for (var i = 0; i < 7; i++) sample(5000)]..sort();
      // ignore: avoid_print
      print(
        'BENCH reviews=$reviews reads=5000 median_us=${times[3]} samples_us=$times',
      );
    });
  }

  test('reveal, preview, rate and Undo offline on an invented deck', () async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.utc(2026, 12, 2, 12);
    final api =
        FakeRecallApi([
            for (var i = 1; i <= 250; i++)
              testCard(
                id: i,
                stability: 8,
                difficulty: 5,
                state: 2,
                due: now,
                lastReview: now.subtract(const Duration(days: 8)),
              ),
          ])
          ..reviewLog = [
            for (var i = 0; i < 1000; i++)
              ReviewLogEntry(id: i, cardId: i, rating: 3, at: now),
          ];
    final store = LocalReviewStore();
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: store,
      clock: () => now,
    );
    addTearDown(controller.dispose);
    await controller.load();
    api.beforeQueue = () async => throw StateError('invented offline queue');
    await controller.refresh();
    expect(controller.state.offline, isTrue);

    Future<int> cycle() async {
      final timer = Stopwatch()..start();
      controller.flip();
      final card = controller.state.current!;
      final interval = controller.previewCurrentIntervals()[Rating.good]!;
      await controller.rate(
        Rating.good,
        presentation: (card: card, interval: interval),
      );
      expect(controller.state.pendingSync, 1);
      await controller.undo();
      timer.stop();
      expect(controller.state.current?.id, 1);
      expect(controller.state.reviewedToday, 1000);
      expect(await store.outbox(), isEmpty);
      return timer.elapsedMicroseconds;
    }

    for (var i = 0; i < 10; i++) {
      await cycle();
    }
    final times = [for (var i = 0; i < 31; i++) await cycle()]..sort();
    // ignore: avoid_print
    print('BENCH offline_cycle median_us=${times[15]} p90_us=${times[27]}');
  });
}
