import 'local_day.dart';
import 'stats_models.dart';

/// Pure rules for attributing reviewed notes to Recall concept nodes.
///
/// Study, remediation, reading, and stats all use this contract. Keeping it in
/// the domain layer prevents those features from depending on the Stats screen's
/// data-loading service just to interpret `node::<id>` tags.
abstract final class ConceptAttribution {
  static const String _nodeTagPrefix = 'node::';
  static const String _nodeNoneSentinel = 'none';
  static final RegExp _whitespace = RegExp(r'\s+');

  /// Module of the reading pages the weekly review synthesizes from German's
  /// ChatGPT and Claude study discussions. Their node ids start with
  /// [chatNodePrefix]; they carry no card tags.
  static const String chatModule = 'From your chats';
  static const String chatNodePrefix = 'chat-';

  /// Chat syntheses updated within the last [days], newest first.
  static List<ConceptPage> recentChatPages({
    required List<ConceptPage> conceptPages,
    required DateTime now,
    int days = 14,
  }) {
    final since = now.subtract(Duration(days: days));
    return [
      for (final page in conceptPages)
        if (page.nodeId.startsWith(chatNodePrefix) &&
            page.updatedAt.isAfter(since))
          page,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  /// Concept-node ids from a space-delimited `notes.tags` string,
  /// order-preserving and deduplicated, excluding the `node::none` sentinel.
  /// Mirrors `recall_signal.py`'s `node_tags` contract.
  static List<String> nodeTags(String? tags) {
    if (tags == null || tags.isEmpty) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final token in tags.split(_whitespace)) {
      if (!token.startsWith(_nodeTagPrefix)) continue;
      final id = token.substring(_nodeTagPrefix.length);
      if (id.isEmpty || id == _nodeNoneSentinel) continue;
      if (seen.add(id)) out.add(id);
    }
    return out;
  }

  /// Reading links are additive: existing node tags first, then explicit pages.
  /// This does not change concept attribution for statistics or scheduling.
  static List<String> readingPageIds(String? tags) {
    final ids = nodeTags(tags).toSet();
    for (final token in (tags ?? '').split(_whitespace)) {
      if (token.startsWith('page::') && token.length > 6) {
        ids.add(token.substring(6));
      }
    }
    return ids.toList();
  }

  static List<ConceptPage> readingPages(String? tags, List<ConceptPage> pages) {
    final byId = {for (final page in pages) page.nodeId: page};
    return [for (final id in readingPageIds(tags)) ?byId[id]];
  }

  /// Primers whose tagged cards have at least one review on [today]'s local
  /// device day.
  static List<ConceptPage> todayConceptPages({
    required List<ReviewLogEntry> reviewLog,
    required Map<String, String> noteTags,
    required List<ConceptPage> conceptPages,
    required DateTime today,
  }) {
    final targetDay = _dayOnly(today);
    final dayOf = LocalDayMemo();
    final reviewedNodeIds = <String>{};
    for (final review in reviewLog) {
      if (dayOf(review.at) != targetDay) continue;
      final guid = review.guid;
      if (guid == null) continue;
      reviewedNodeIds.addAll(nodeTags(noteTags[guid]));
    }

    return [
      for (final page in conceptPages)
        if (reviewedNodeIds.contains(page.nodeId)) page,
    ]..sort((a, b) => a.title.compareTo(b.title));
  }

  /// When each node's cards were last reviewed, over the last [days] local
  /// device days, today included.
  static Map<String, DateTime> lastReviewed({
    required List<ReviewLogEntry> reviewLog,
    required Map<String, String> noteTags,
    required DateTime today,
    int days = 3,
  }) {
    final from = DateTime(today.year, today.month, today.day - (days - 1));
    final until = DateTime(today.year, today.month, today.day + 1);
    // The latest review of a note is the one that counts, so its tags are read
    // once, however long the history is.
    final notes = <String, DateTime>{};
    for (final review in reviewLog) {
      final guid = review.guid;
      if (guid == null || review.at.isBefore(from)) continue;
      if (!review.at.isBefore(until)) continue;
      final seen = notes[guid];
      if (seen == null || review.at.isAfter(seen)) notes[guid] = review.at;
    }
    final nodes = <String, DateTime>{};
    notes.forEach((guid, at) {
      for (final node in nodeTags(noteTags[guid])) {
        final seen = nodes[node];
        if (seen == null || at.isAfter(seen)) nodes[node] = at;
      }
    });
    return nodes;
  }

  static DateTime _dayOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);
}
