import 'stats_models.dart';

/// How long the cards left today will take, from his own recent pace.
///
/// Same rule as Recall Hub's `lib/pace.ts`: the middle (median) time per card
/// over the last two weeks of timed reviews. A card left on screen for more
/// than two minutes was a pause and is ignored. With fewer than [minSamples]
/// timed reviews there is no estimate rather than a guess.
abstract final class StudyPace {
  static const minSamples = 20;
  static const pause = Duration(minutes: 2);
  static const window = Duration(days: 14);

  static Duration? perCard(
    Iterable<ReviewLogEntry> reviews, {
    required DateTime now,
  }) {
    final since = now.subtract(window);
    final times = <int>[
      for (final review in reviews)
        if (review.elapsedMs case final ms?
            when ms > 0 &&
                ms <= pause.inMilliseconds &&
                !review.at.isBefore(since))
          ms,
    ]..sort();
    if (times.length < minSamples) return null;
    final mid = times.length ~/ 2;
    final median = times.length.isOdd
        ? times[mid]
        : ((times[mid - 1] + times[mid]) / 2).round();
    return Duration(milliseconds: median);
  }

  /// "about 6 min" for [cards] left, or null with no pace or no cards.
  static String? minutesLeft(int cards, Duration? perCard) {
    if (perCard == null || cards <= 0) return null;
    final minutes = cards * perCard.inMilliseconds / 60000;
    if (minutes < 59.5) {
      final whole = minutes.round();
      return 'about ${whole < 1 ? 1 : whole} min';
    }
    final rounded = (minutes / 5).round() * 5;
    final hours = rounded ~/ 60, rest = rounded % 60;
    return rest == 0 ? 'about $hours h' : 'about $hours h $rest min';
  }
}
