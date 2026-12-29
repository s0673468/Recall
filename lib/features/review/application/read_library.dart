import '../data/card_search_index.dart' show SearchWords, foldCardSearchText;
import '../domain/concept_attribution.dart';
import '../domain/stats_models.dart';

typedef Chapter = ({String name, List<ConceptPage> pages});

/// What Read shows, worked out once from what was loaded. Opening a chapter or
/// typing a letter draws the page again, and none of this changes with it.
class ReadLibrary {
  ReadLibrary({
    required this.reviewLog,
    required this.noteTags,
    required this.conceptNodes,
    required this.conceptPages,
  });

  final List<ReviewLogEntry> reviewLog;
  final Map<String, String> noteTags;
  final List<ConceptNodeInfo> conceptNodes;
  final List<ConceptPage> conceptPages;

  /// The shared cache hands out the same lists until something new was read.
  bool isOf(
    List<ReviewLogEntry> log,
    Map<String, String> tags,
    List<ConceptNodeInfo> nodes,
    List<ConceptPage> pages,
  ) =>
      identical(log, reviewLog) &&
      identical(tags, noteTags) &&
      identical(nodes, conceptNodes) &&
      identical(pages, conceptPages);

  late final Map<String, ConceptPage> _byId = {
    for (final page in conceptPages) page.nodeId: page,
  };

  late final Map<String, String> _chapterOf = {
    for (final node in conceptNodes) node.nodeId: node.module,
  };

  /// Chapters in order, pages without one last, chat pages after the course.
  late final List<Chapter> chapters = _chapters();

  List<Chapter> _chapters() {
    final chapters = <String, List<ConceptPage>>{};
    for (final page in conceptPages) {
      final name = _chapterOf[page.nodeId]?.trim() ?? '';
      (chapters[name] ??= []).add(page);
    }
    int place(String name) => name.isEmpty
        ? 2
        : name == ConceptAttribution.chatModule
        ? 1
        : 0;
    final names = chapters.keys.toList()
      ..sort((a, b) {
        final byPlace = place(a).compareTo(place(b));
        return byPlace != 0 ? byPlace : a.compareTo(b);
      });
    return [
      for (final name in names)
        (
          name: name.isEmpty ? 'Everything else' : name,
          pages: chapters[name]!
            ..sort(
              (a, b) => name == ConceptAttribution.chatModule
                  ? b.updatedAt.compareTo(a.updatedAt)
                  : a.title.compareTo(b.title),
            ),
        ),
    ];
  }

  late final List<ConceptPage> _inOrder = [
    for (final chapter in chapters) ...chapter.pages,
  ];

  /// The one below [page] in the contents, or null at the very end.
  ConceptPage? after(ConceptPage page) {
    final at = _inOrder.indexWhere((other) => other.nodeId == page.nodeId);
    return at < 0 || at + 1 >= _inOrder.length ? null : _inOrder[at + 1];
  }

  ({DateTime day, List<ConceptPage> pages})? _recent;

  /// The last days' topics, the latest first. [justHad] comes from this device:
  /// the server hears of them a little later.
  List<ConceptPage> lately(DateTime now, List<String> justHad) {
    final day = DateTime(now.year, now.month, now.day);
    var recent = _recent;
    if (recent == null || recent.day != day) {
      final last = ConceptAttribution.lastReviewed(
        reviewLog: reviewLog,
        noteTags: noteTags,
        today: now,
      );
      recent = _recent = (
        day: day,
        pages:
            [
              for (final page in conceptPages)
                if (last.containsKey(page.nodeId)) page,
            ]..sort((a, b) {
              final byReview = last[b.nodeId]!.compareTo(last[a.nodeId]!);
              return byReview != 0 ? byReview : a.title.compareTo(b.title);
            }),
      );
    }
    return {for (final id in justHad) ?_byId[id], ...recent.pages}.toList();
  }

  late final List<({ConceptPage page, String title, String chapter})> _named = [
    for (final page in conceptPages)
      (
        page: page,
        title: foldCardSearchText(page.title),
        chapter: foldCardSearchText(_chapterOf[page.nodeId] ?? ''),
      ),
  ]..sort((a, b) => a.page.title.compareTo(b.page.title));

  /// Topics called [query] first, those that only sit in such a chapter last.
  List<ConceptPage> find(String query) {
    final words = SearchWords(query);
    if (words.isEmpty) return const [];
    final starts = <ConceptPage>[], titled = <ConceptPage>[];
    final inChapter = <ConceptPage>[];
    for (final (:page, :title, :chapter) in _named) {
      if (title.startsWith(words.phrase)) {
        starts.add(page);
      } else if (words.allIn(title, chapter)) {
        // Most pages do not match. Check title-only rank only for a hit.
        (words.allIn(title) ? titled : inChapter).add(page);
      }
    }
    return starts
      ..addAll(titled)
      ..addAll(inChapter);
  }
}
