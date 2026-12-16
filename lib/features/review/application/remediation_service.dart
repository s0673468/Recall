import '../data/local_review_store.dart';
import '../data/recall_api.dart';
import '../domain/stats_models.dart';
import 'stats_service.dart';

/// The local data needed to turn queued node ids into readable primer rows.
/// Nothing in this record is written back to Supabase.
class RemediationData {
  final List<LocalRemediationItem> queue;
  final List<ConceptNodeInfo> conceptNodes;
  final List<ConceptPage> conceptPages;

  const RemediationData({
    required this.queue,
    required this.conceptNodes,
    required this.conceptPages,
  });

  List<ConceptPage> get visiblePages => visibleRemediationPages(
    queue: queue,
    conceptNodes: conceptNodes,
    conceptPages: conceptPages,
  );
}

/// Loads the existing read/primer linkage alongside the private local queue.
class RemediationService {
  final RecallApi api;
  final LocalReviewStore store;

  const RemediationService({required this.api, required this.store});

  Future<RemediationData> load({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final stats = StatsService(api);
    final (queue, nodes, pages) = await (
      store.remediationQueue(now: at),
      stats.loadConceptNodes(),
      stats.loadConceptPages(),
    ).wait;
    return RemediationData(
      queue: queue,
      conceptNodes: nodes,
      conceptPages: pages,
    );
  }
}

/// Resolves queue ids to actual primer pages, preserving the queue's oldest-first order.
/// Missing node/page ids are intentionally ignored until the primer metadata
/// exists; the disposable queue itself remains local and harmless.
List<ConceptPage> visibleRemediationPages({
  required List<LocalRemediationItem> queue,
  required List<ConceptNodeInfo> conceptNodes,
  required List<ConceptPage> conceptPages,
}) {
  final resolvedNodes = {for (final node in conceptNodes) node.nodeId};
  final pagesByNode = {for (final page in conceptPages) page.nodeId: page};
  final seen = <String>{};
  final visible = <ConceptPage>[];
  for (final item in queue) {
    if (!seen.add(item.nodeId)) continue;
    if (!resolvedNodes.contains(item.nodeId)) continue;
    final page = pagesByNode[item.nodeId];
    if (page == null) continue;
    visible.add(page);
    if (visible.length == LocalReviewStore.maxDailyRemediations) break;
  }
  return visible;
}
