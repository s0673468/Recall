import 'dart:math' as math;

import 'stats_models.dart';
import 'study_day.dart';

/// Cards that came back when they were due, over the four weeks up to [day].
class MemoryPoint {
  const MemoryPoint({
    required this.day,
    required this.total,
    required this.passed,
  });

  /// The last study day of the four weeks.
  final DateTime day;
  final int total;
  final int passed;

  /// The month most of these four weeks were in.
  int get month => day.subtract(const Duration(days: 14)).month;

  /// Fewer cards than this say more about luck than about memory.
  static const enough = 20;

  /// Unknown, never zero, when there is too little to go on.
  double? get rate => total < enough ? null : passed / total;

  /// Of every 100 cards. Scales the whole count first, so 57 of 200 is 29.
  int? get ofHundred => rate == null ? null : (passed * 100 / total).round();
}

enum MemoryDirection { more, same, less, unknown }

/// "Am I remembering more?" as one line: each week, how the last four weeks
/// went, up to about five months back.
class MemoryTrend {
  const MemoryTrend(this.points);

  static const windowDays = 28;
  static const weeks = 23;

  /// Oldest first.
  final List<MemoryPoint> points;

  MemoryPoint get now => points.last;

  /// What [now] is compared with: the start of the line he sees, so the words
  /// and the picture always agree. At least four weeks back, so the two never
  /// share a review.
  MemoryPoint get before => points
      .take(points.length - windowDays ~/ 7)
      .firstWhere((point) => point.rate != null, orElse: () => points.first);

  /// Only a change bigger than chance counts as a change.
  MemoryDirection get direction {
    final a = before.rate, b = now.rate;
    if (a == null || b == null) return MemoryDirection.unknown;
    final both = (before.passed + now.passed) / (before.total + now.total);
    final chance = math.sqrt(
      both * (1 - both) * (1 / before.total + 1 / now.total),
    );
    if ((b - a).abs() < math.max(.015, 1.3 * chance)) {
      return MemoryDirection.same;
    }
    return b > a ? MemoryDirection.more : MemoryDirection.less;
  }

  factory MemoryTrend.of(
    List<ReviewLogEntry> reviews, {
    required DateTime now,
  }) {
    final end = StudyDay.end(now);
    const days = windowDays + (weeks - 1) * 7;
    final total = List.filled(days, 0), passed = List.filled(days, 0);
    for (final (:at, :remembered) in scheduledReviews(reviews, before: end)) {
      final ago = end.difference(at).inMicroseconds ~/ _day;
      if (ago >= days) continue;
      total[ago]++;
      if (remembered) passed[ago]++;
    }
    final last = StudyDay.start(now);
    return MemoryTrend([
      for (var week = weeks - 1; week >= 0; week--)
        () {
          var all = 0, good = 0;
          for (var day = week * 7; day < week * 7 + windowDays; day++) {
            all += total[day];
            good += passed[day];
          }
          return MemoryPoint(
            day: last.subtract(Duration(days: week * 7)),
            total: all,
            passed: good,
          );
        }(),
    ]);
  }

  static const _day = Duration.microsecondsPerDay;
}

/// The reviews that tested memory: a card that was due came up, and it was
/// remembered unless he pressed Again (Anki's true-retention rule). Learning
/// steps and repeats of a card he just missed don't count.
Iterable<({DateTime at, bool remembered})> scheduledReviews(
  List<ReviewLogEntry> reviews, {
  required DateTime before,
}) sync* {
  final ordered = [
    for (final review in reviews)
      if (review.at.isBefore(before)) review,
  ];
  // The server already returns rows oldest first; only sort when needed.
  for (var i = 1; i < ordered.length; i++) {
    if (ordered[i].at.isBefore(ordered[i - 1].at)) {
      ordered.sort((a, b) => a.at.compareTo(b.at));
      break;
    }
  }
  final stateAfter = <int, int?>{};
  for (final review in ordered) {
    final id = review.cardId;
    final previous = id == null ? null : stateAfter[id];
    if (id != null) stateAfter[id] = review.stateAfter;
    // Old rows may not carry state_after and stay in. A real lapse enters
    // relearning (3) and counts; a repeat during relearning does not, nor does
    // the press that graduates the card back to review (2). Rows without a
    // known predecessor keep the careful over-count.
    final counts =
        review.stateAfter == null ||
        (previous != 3 &&
            (review.stateAfter == 2 ||
                (review.stateAfter == 3 && review.rating == 1)));
    if (counts) yield (at: review.at, remembered: review.rating >= 2);
  }
}
