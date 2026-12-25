import '../data/recall_api.dart';
import '../data/recall_read_cache.dart';
import '../domain/concept_attribution.dart';
import '../domain/stats_models.dart';
import '../domain/study_day.dart';

/// The history and concept data that Stats, Read and "Try it" share, read once
/// through [RecallReadCache], and which topics that history says are weak.
class StatsService {
  final RecallApi api;
  const StatsService(this.api);

  /// Concepts (node-retention) window + rank floor — mirror `metis
  /// recall-signal`: a fortnight of reviews, ranked only once a node clears the
  /// floor. Kept in sync with recall_signal.py's REVIEW_WINDOW_DAYS.
  static const int conceptWindowDays = 14;
  static const int conceptMinReviews = 4;

  /// The review-log window Stats, Read, and remediation share.
  static const int reviewLogDays = 26 * 7 + 7;

  RecallReadCache get _cache => RecallReadCache.of(api);

  /// Loaders read through [RecallReadCache], so surfaces mounted together
  /// share one request and a tab revisit reuses a fresh result. [refresh]
  /// always goes to the network (pull-to-refresh).
  Future<List<ReviewLogEntry>> loadReviewLog({bool refresh = false}) =>
      _cache.read(
        'review_log:$reviewLogDays',
        () => api.fetchReviewLog(days: reviewLogDays),
        refresh: refresh,
        reviewDependent: true,
      );

  Future<Map<String, String>> loadNoteTags({bool refresh = false}) =>
      _cache.read('note_tags', () => api.fetchNoteTags(), refresh: refresh);

  Future<List<ConceptNodeInfo>> loadConceptNodes({bool refresh = false}) =>
      _cache.read(
        'concept_nodes',
        () => api.fetchConceptNodes(),
        refresh: refresh,
      );

  Future<List<ConceptPage>> loadConceptPages({bool refresh = false}) =>
      _cache.read(
        'concept_pages',
        () => api.fetchConceptPages(),
        refresh: refresh,
        keepLastSuccess: true,
      );

  // ── Concepts (METIS node retention) ──

  /// Per-node Again-rate over the last [window] days, weakest-first — which
  /// topics are worth reading again. Semantics mirror `metis recall-signal` exactly:
  ///
  ///  * pass = rating ≥ 2, fail = rating 1 (Again);
  ///  * a note's reviews attribute to EVERY `node::<id>` tag it carries
  ///    (`node::none` excluded via [ConceptAttribution.nodeTags]);
  ///  * unresolved node IDs are ignored until their `concept_nodes` row syncs;
  ///  * only nodes with ≥ [minReviews] reviews in the window are ranked
  ///    (Again-rate descending); the rest are counted in `notEnoughData`;
  ///  * `coveredNodeCount` is every resolved node with ≥ 1 review in the window
  ///    (the coverage numerator).
  ///
  /// [noteTags] maps note guid -> raw tags string. Reviews whose guid is absent
  /// from the map (untagged, or the log row predates guid capture) contribute to
  /// nothing. Pure — no I/O.
  static ({List<NodeRetention> ranked, int notEnoughData, int coveredNodeCount})
  computeNodeRetention({
    required List<ReviewLogEntry> reviewLog,
    required Map<String, String> noteTags,
    required List<ConceptNodeInfo> conceptNodes,
    required DateTime now,
    int window = conceptWindowDays,
    int minReviews = conceptMinReviews,
  }) {
    // Whole study days, so comparing the instants is the same as comparing the
    // days, and the months before the window cost next to nothing.
    final until = StudyDay.end(now);
    final cutoff = until.subtract(Duration(days: window));

    final byNote = <String, ({int all, int missed})>{};
    for (final r in reviewLog) {
      final guid = r.guid;
      if (guid == null || r.at.isBefore(cutoff)) continue;
      if (!r.at.isBefore(until)) continue;
      final so = byNote[guid] ?? (all: 0, missed: 0);
      // Anki true-retention convention: anything but Again is a pass.
      byNote[guid] = (
        all: so.all + 1,
        missed: so.missed + (r.rating >= 2 ? 0 : 1),
      );
    }

    final reviews = <String, int>{};
    final again = <String, int>{};
    byNote.forEach((guid, count) {
      for (final nid in ConceptAttribution.nodeTags(noteTags[guid])) {
        reviews[nid] = (reviews[nid] ?? 0) + count.all;
        again[nid] = (again[nid] ?? 0) + count.missed;
      }
    });

    final info = {for (final c in conceptNodes) c.nodeId: c};
    final all = [
      for (final entry in reviews.entries)
        if (info.containsKey(entry.key))
          NodeRetention(
            nodeId: entry.key,
            title: info[entry.key]?.title,
            module: info[entry.key]?.module,
            reviews: entry.value,
            againCount: again[entry.key] ?? 0,
          ),
    ];

    final ranked = all.where((n) => n.reviews >= minReviews).toList()
      ..sort((a, b) {
        final byRate = b.againRate.compareTo(a.againRate); // weakest first
        if (byRate != 0) return byRate;
        final byVolume = b.reviews.compareTo(a.reviews); // more evidence first
        if (byVolume != 0) return byVolume;
        return a.nodeId.compareTo(b.nodeId); // stable tiebreak
      });

    return (
      ranked: ranked,
      notEnoughData: all.length - ranked.length,
      coveredNodeCount: all.length,
    );
  }
}
