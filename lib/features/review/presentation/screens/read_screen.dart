import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../core/widgets/book/book_link.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/remediation_service.dart';
import '../../application/review_controller.dart';
import '../../application/stats_service.dart';
import '../../data/card_search_index.dart';
import '../../data/local_review_store.dart';
import '../../data/recall_api.dart';
import '../../domain/concept_attribution.dart';
import '../../data/models.dart' show ReviewCard;
import '../../domain/stats_models.dart';
import 'card_page_screen.dart';
import 'primer_screen.dart';

typedef _ReadData = ({
  List<ReviewLogEntry> reviewLog,
  Map<String, String> noteTags,
  List<ConceptNodeInfo> conceptNodes,
  List<ConceptPage> conceptPages,
});

typedef _Chapter = ({String name, List<ConceptPage> pages});

/// The contents page: what to reread, what you were just studying, and every
/// chapter. One line finds an explainer or a card.
class ReadScreen extends StatefulWidget {
  final RecallApi api;
  final LocalReviewStore store;

  /// Adds the cards saved on this device to the search.
  final ReviewController? controller;
  final DateTime Function() clock;

  ReadScreen({
    super.key,
    required this.api,
    LocalReviewStore? store,
    this.controller,
    this.clock = DateTime.now,
  }) : store = store ?? LocalReviewStore();

  /// Short enough to take in at a glance.
  static const recentLimit = 5;

  @override
  State<ReadScreen> createState() => ReadScreenState();
}

class ReadScreenState extends State<ReadScreen> {
  late final StatsService _service = StatsService(widget.api);
  late Future<_ReadData> _data;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  final _open = <String>{};
  Future<CardSearchIndex>? _cards;
  bool _cardsFailed = false;

  /// What he missed today and what he just had, kept up while he studies, so
  /// the page is right the moment he opens it and nothing moves after.
  List<LocalRemediationItem> _missed = const [];
  int? _missedRevision;
  final _justHad = <String>[];
  ReviewCard? _card;
  bool _answered = false;

  bool get _searching => _query.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    widget.store.completedRemediations.addListener(_onRead);
    widget.store.snapshotRevision.addListener(_onCardsSaved);
    widget.controller?.addListener(_onStudy);
    _query.addListener(_onQuery);
    _fetch();
  }

  @override
  void didUpdateWidget(ReadScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller?.removeListener(_onStudy);
      widget.controller?.addListener(_onStudy);
    }
    if (widget.store == oldWidget.store) return;
    oldWidget.store.completedRemediations.removeListener(_onRead);
    oldWidget.store.snapshotRevision.removeListener(_onCardsSaved);
    widget.store.completedRemediations.addListener(_onRead);
    widget.store.snapshotRevision.addListener(_onCardsSaved);
  }

  @override
  void dispose() {
    widget.store.completedRemediations.removeListener(_onRead);
    widget.store.snapshotRevision.removeListener(_onCardsSaved);
    widget.controller?.removeListener(_onStudy);
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  void _onRead() => setState(_fetch);

  /// Only takes note. The page is out of sight while he studies, and drawing it
  /// again would cost the card its smooth turn.
  void _onStudy() {
    final controller = widget.controller!;
    final card = controller.state.current;
    if (card?.id != _card?.id) {
      // One that leaves without its answer, as after Undo, is still to come,
      // and its topic would give it away.
      if (_answered) {
        for (final id in ConceptAttribution.nodeTags(_card?.tags).reversed) {
          _justHad
            ..remove(id)
            ..insert(0, id);
        }
      }
      _card = card;
      _answered = false;
    }
    if (controller.state.showBack) _answered = true;
    if (controller.remediationRevision != _missedRevision) {
      _missedRevision = controller.remediationRevision;
      _readMissed().ignore();
    }
  }

  Future<void> _readMissed() async =>
      _missed = await widget.store.remediationQueue();

  void _onCardsSaved() {
    if (_cards != null) setState(() => _cards = null);
  }

  /// Cards are read from this device only once a search needs them.
  /// The next letter tries once more after a failed read.
  void _onQuery() => setState(() {
    if (_cardsFailed) _cards = null;
    if (_searching) _cards ??= _loadCards()..ignore();
  });

  String? get _owner {
    final controller = widget.controller;
    final id = controller?.currentUser?.id;
    return id != null && controller!.store.isActiveOwner(id) ? id : null;
  }

  Future<CardSearchIndex> _loadCards() async {
    _cardsFailed = false;
    final owner = _owner;
    try {
      final saved = owner == null
          ? const <String>[]
          : await widget.controller!.store.searchSnapshots(owner);
      // The account can change while the cards are being read.
      return await CardSearchIndex.build(
        owner ?? '',
        owner == null || owner != _owner
            ? const []
            : [
                ...saved,
                // Without a date, so a saved copy of the same card wins.
                jsonEncode({
                  'queue': [
                    for (final card in widget.controller!.ratedCards)
                      card.toJson(),
                  ],
                }),
              ],
      );
    } catch (_) {
      _cardsFailed = true;
      rethrow;
    }
  }

  void _fetch({bool refresh = false}) {
    _data = () async {
      final results = await Future.wait<Object?>([
        _service.loadReviewLog(refresh: refresh),
        _service.loadNoteTags(refresh: refresh),
        _service.loadConceptNodes(refresh: refresh),
        _service.loadConceptPages(refresh: refresh),
        _readMissed(),
      ]);
      return (
        reviewLog: results[0] as List<ReviewLogEntry>,
        noteTags: results[1] as Map<String, String>,
        conceptNodes: results[2] as List<ConceptNodeInfo>,
        conceptPages: results[3] as List<ConceptPage>,
      );
    }();
    // The page shows the failure; nothing else waits for this load.
    _data.ignore();
  }

  /// Tab revisits reuse fresh shared data; pulling down reads the server.
  Future<void> reload({bool refresh = false}) async {
    setState(() => _fetch(refresh: refresh));
    try {
      await _data;
    } catch (_) {}
  }

  Future<void> _openPage(ConceptPage page, List<ConceptNodeInfo> nodes) async {
    // Otherwise the keyboard is back over the list when the page closes.
    _queryFocus.unfocus();
    unawaited(widget.store.primerOpened(page.nodeId));
    await Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: recallRunsAsNativeIos(),
        builder: (_) =>
            PrimerScreen(page: page, conceptNodes: nodes, tryIt: true),
      ),
    );
  }

  void _openCard(CardSearchHit hit) {
    if (_owner == null) return;
    _queryFocus.unfocus();
    Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: recallRunsAsNativeIos(),
        builder: (_) => CardPageScreen(card: hit.card),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_ReadData>(
    future: _data,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final failed =
          snapshot.hasError && snapshot.connectionState == ConnectionState.done;
      return BookSpread(
        storageKey: 'recall_read',
        onRefresh: () => reload(refresh: true),
        top: 8,
        left: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BookField(
              fieldKey: const Key('recall_primer_search'),
              controller: _query,
              focusNode: _queryFocus,
              // One line, also with large text.
              hint: MediaQuery.textScalerOf(context).scale(1) > 1.3
                  ? 'Find'
                  : 'Find a topic or a card',
              semanticsLabel: 'Find a topic or a card',
              clearable: true,
              action: TextInputAction.search,
            ),
            if (data != null && !_searching) ..._now(data),
          ],
        ),
        right: failed
            ? [SliverToBoxAdapter(child: _Problem(onRetry: _retry))]
            : data == null
            ? [
                SliverToBoxAdapter(
                  child: Semantics(
                    label: 'Loading',
                    child: const SizedBox(height: 1),
                  ),
                ),
              ]
            : _searching
            ? _found(data)
            : _contents(data),
      );
    },
  );

  void _retry() => unawaited(reload(refresh: true));

  /// What today asks for: topics he missed first, then the ones he just had.
  List<Widget> _now(_ReadData data) {
    final now = widget.clock();
    final reread = visibleRemediationPages(
      queue: _missed,
      conceptNodes: data.conceptNodes,
      conceptPages: data.conceptPages,
    ).take(ReadScreen.recentLimit).toList();
    final lately = _lately(data, now)
        .where((page) => !reread.contains(page))
        .take(ReadScreen.recentLimit - reread.length)
        .toList();
    final chats = ConceptAttribution.recentChatPages(
      conceptPages: data.conceptPages,
      now: now,
    );
    return [
      for (final (label, pages) in [
        ('Reread', reread),
        ('Lately', lately),
        ('From your chats', chats),
      ])
        if (pages.isNotEmpty) ...[
          BookLabel(label, top: 28),
          for (final page in pages)
            BookEntry(
              key: ValueKey('recall_primer_row_${page.nodeId}'),
              title: page.title,
              onTap: () => unawaited(_openPage(page, data.conceptNodes)),
            ),
        ],
    ];
  }

  /// The last days' topics, the latest first. Today's come from this device:
  /// the server hears of them a little later.
  List<ConceptPage> _lately(_ReadData data, DateTime now) {
    final pages = ConceptAttribution.recentConceptPages(
      reviewLog: data.reviewLog,
      noteTags: data.noteTags,
      conceptPages: data.conceptPages,
      today: now,
    );
    final last = <String, DateTime>{};
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    for (final review in data.reviewLog) {
      if (review.guid == null || !review.at.isBefore(tomorrow)) continue;
      for (final id in ConceptAttribution.nodeTags(
        data.noteTags[review.guid],
      )) {
        final seen = last[id];
        if (seen == null || review.at.isAfter(seen)) last[id] = review.at;
      }
    }
    final byId = {for (final page in data.conceptPages) page.nodeId: page};
    return {
      for (final id in _justHad) ?byId[id],
      ...[...pages]..sort((a, b) {
        final byReview = last[b.nodeId]!.compareTo(last[a.nodeId]!);
        return byReview != 0 ? byReview : a.title.compareTo(b.title);
      }),
    }.toList();
  }

  /// Chapters in order, pages without one last, chat pages after the course.
  static List<_Chapter> _chapters(
    List<ConceptPage> pages,
    List<ConceptNodeInfo> nodes,
  ) {
    final chapterOf = {for (final node in nodes) node.nodeId: node.module};
    final chapters = <String, List<ConceptPage>>{};
    for (final page in pages) {
      final name = chapterOf[page.nodeId]?.trim() ?? '';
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

  List<Widget> _contents(_ReadData data) {
    final spread = BookLayout.isSpread(context);
    if (data.conceptPages.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: spread ? 0 : 28),
            child: Text(
              'Nothing to read yet.',
              style: RecallType.say(context.palette.soft),
            ),
          ),
        ),
      ];
    }
    final chapters = _chapters(data.conceptPages, data.conceptNodes);
    // One flat run of lines, so 349 explainers cost only the ones in view.
    final lines = <({String chapter, ConceptPage? page})>[
      for (final chapter in chapters) ...[
        (chapter: chapter.name, page: null),
        if (_open.contains(chapter.name))
          for (final page in chapter.pages) (chapter: chapter.name, page: page),
      ],
    ];
    return [
      SliverToBoxAdapter(child: BookLabel('Contents', top: spread ? 0 : 28)),
      SliverList.builder(
        key: const Key('recall_read_library'),
        itemCount: lines.length,
        itemBuilder: (context, index) {
          final (:chapter, :page) = lines[index];
          if (page != null) {
            return BookEntry(
              key: ValueKey('recall_contents_${page.nodeId}'),
              title: page.title,
              indent: 24,
              onTap: () => unawaited(_openPage(page, data.conceptNodes)),
            );
          }
          final open = _open.contains(chapter);
          return BookEntry(
            key: ValueKey('recall_chapter_$chapter'),
            title: chapter,
            strong: open,
            expanded: open,
            onTap: () => setState(
              () => open ? _open.remove(chapter) : _open.add(chapter),
            ),
          );
        },
      ),
    ];
  }

  List<Widget> _found(_ReadData data) {
    final spread = BookLayout.isSpread(context);
    final query = foldCardSearchText(_query.text);
    final chapterOf = {
      for (final node in data.conceptNodes) node.nodeId: node.module,
    };
    final titled = <ConceptPage>[], inChapter = <ConceptPage>[];
    for (final page in data.conceptPages) {
      if (foldCardSearchText(page.title).contains(query)) {
        titled.add(page);
      } else if (foldCardSearchText(
        chapterOf[page.nodeId] ?? '',
      ).contains(query)) {
        inChapter.add(page);
      }
    }
    titled.sort((a, b) {
      final starts =
          (foldCardSearchText(a.title).startsWith(query) ? 0 : 1) -
          (foldCardSearchText(b.title).startsWith(query) ? 0 : 1);
      return starts != 0 ? starts : a.title.compareTo(b.title);
    });
    inChapter.sort((a, b) => a.title.compareTo(b.title));
    final pages = [...titled, ...inChapter];
    return [
      if (pages.isNotEmpty) ...[
        SliverToBoxAdapter(child: BookLabel('Topics', top: spread ? 0 : 28)),
        SliverList.builder(
          itemCount: pages.length,
          itemBuilder: (context, index) => BookEntry(
            key: ValueKey('recall_primer_row_${pages[index].nodeId}'),
            title: pages[index].title,
            onTap: () => unawaited(_openPage(pages[index], data.conceptNodes)),
          ),
        ),
      ],
      FutureBuilder<CardSearchIndex>(
        future: _cards,
        builder: (context, snapshot) {
          final hits =
              snapshot.data?.find(_owner ?? '', _query.text) ?? const [];
          final waiting = snapshot.connectionState != ConnectionState.done;
          if (hits.isEmpty) {
            return SliverToBoxAdapter(
              child: (pages.isNotEmpty && !snapshot.hasError) || waiting
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: EdgeInsets.only(top: spread ? 0 : 28),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          snapshot.hasError
                              ? 'Your cards couldn’t be searched just now.'
                              : 'Nothing with those words.',
                          style: RecallType.say(context.palette.soft),
                        ),
                      ),
                    ),
            );
          }
          return SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: BookLabel(
                  'Cards',
                  top: spread && pages.isEmpty ? 0 : 28,
                ),
              ),
              SliverList.builder(
                itemCount: hits.length,
                itemBuilder: (context, index) {
                  final hit = hits[index];
                  return BookEntry(
                    key: ValueKey('recall_card_hit_${hit.card.id}'),
                    title: hit.front.isEmpty ? 'Card' : hit.front,
                    note: hit.match == hit.front ? null : hit.match,
                    maxLines: 2,
                    onTap: () => _openCard(hit),
                  );
                },
              ),
            ],
          );
        },
      ),
    ];
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: BookLayout.isSpread(context) ? 0 : 28),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            'Couldn’t load the explainers.',
            style: RecallType.say(context.palette.soft),
          ),
        ),
        const SizedBox(height: 4),
        BookLink(
          key: const Key('recall_read_retry'),
          label: 'Try again',
          onTap: onRetry,
        ),
      ],
    ),
  );
}
