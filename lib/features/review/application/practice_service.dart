import '../data/models.dart';
import '../data/recall_api.dart';
import '../domain/concept_attribution.dart';
import '../domain/daily_review_event.dart';
import '../domain/stats_models.dart';
import '../domain/study_day.dart';
import 'review_controller.dart';
import 'stats_service.dart';

typedef PracticeTopic = ({
  ConceptNodeInfo node,
  ConceptPage page,
  List<ReviewCard> cards,
});

/// Cards he keeps missing, per topic, weakest topic first. [nodeId] asks for
/// one topic only. The last rating can still be held locally for Undo.
Future<List<PracticeTopic>> loadPractice({
  required RecallApi api,
  required ReviewController controller,
  required DateTime now,
  String? nodeId,
}) async {
  final service = StatsService(api);
  final (pending, log, tags, nodes, pages) = await (
    controller.store.outbox(),
    service.loadReviewLog(),
    service.loadNoteTags(),
    service.loadConceptNodes(),
    service.loadConceptPages(),
  ).wait;
  final start = StudyDay.start(
    now,
  ).subtract(const Duration(days: StatsService.conceptWindowDays - 1));
  final end = StudyDay.end(now);
  final history = log
      .where((r) => !r.at.isBefore(start) && r.at.isBefore(end))
      .toList();
  final known = history.map((r) => r.clientEventId).whereType<String>().toSet();
  for (final row in pending) {
    final event = DailyReviewEvent.fromPending(row);
    if (event == null ||
        event.at.isBefore(start) ||
        !event.at.isBefore(end) ||
        known.contains(row['client_id'])) {
      continue;
    }
    history.add(
      ReviewLogEntry(
        at: event.at,
        rating: row['rating'] as int,
        guid: row['guid'] as String?,
        cardId: row['card_id'] as int?,
      ),
    );
  }
  final ranked = StatsService.computeNodeRetention(
    reviewLog: history,
    noteTags: tags,
    conceptNodes: nodes,
    now: now,
  ).ranked;
  final byNode = {
    for (final page in pages)
      if (page.bodyHtml.trim().isNotEmpty) page.nodeId: page,
  };
  final candidates = {
    for (final node in ranked)
      if (node.againCount >= 2 &&
          (nodeId == null || node.nodeId == nodeId) &&
          byNode.containsKey(node.nodeId))
        node.nodeId,
  };
  if (candidates.isEmpty) return [];
  final misses = <String, Map<int, Set<DateTime>>>{};
  for (final review in history) {
    final id = review.cardId;
    if (review.rating != 1 || id == null) continue;
    for (final node in ConceptAttribution.nodeTags(tags[review.guid])) {
      if (!candidates.contains(node)) continue;
      ((misses[node] ??= {})[id] ??= {}).add(StudyDay.start(review.at));
    }
  }
  final ids = misses.values.expand((m) => m.keys).toSet();
  if (ids.isEmpty) return [];
  final (cards, hidden) = await (
    api.fetchPracticeCards(ids),
    api.fetchHiddenCardIds(),
  ).wait;
  final state = controller.state;
  final allowed = {
    for (final deck in state.decks)
      if (isAutomaticReviewDeckName(deck.name) ||
          deck.deckId == state.deckFilter)
        deck.deckId,
  };
  final excluded = {...hidden, ...controller.hiddenCardIds};
  // A card still to come today must not show its answer here first.
  final next = {for (final card in state.queue.skip(state.index)) card.id};
  final today = StudyDay.start(now);
  final done = {
    for (final review in history)
      if (!review.at.isBefore(today)) review.cardId,
  };
  bool stillToCome(ReviewCard card) =>
      next.contains(card.id) ||
      (!done.contains(card.id) && (card.due?.isBefore(end) ?? false));
  final available = {
    for (final card in cards)
      if (!excluded.contains(card.id) &&
          allowed.contains(card.deckId) &&
          !stillToCome(card))
        card.id: card,
  };
  final choices = <PracticeTopic>[];
  for (final node in ranked) {
    final days = <DateTime>{};
    final eligible = <ReviewCard>[];
    final missed = misses[node.nodeId];
    if (missed == null) continue;
    for (final entry in missed.entries) {
      final card = available[entry.key];
      if (card == null) continue;
      days.addAll(entry.value);
      eligible.add(card);
    }
    if (days.length < 2) continue;
    choices.add((
      node: nodes.firstWhere((n) => n.nodeId == node.nodeId),
      page: byNode[node.nodeId]!,
      cards: eligible,
    ));
    if (choices.length == 3) break;
  }
  return choices;
}
