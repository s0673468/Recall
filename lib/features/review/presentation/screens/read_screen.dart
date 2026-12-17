import 'dart:async';

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/recall_content_swap.dart';
import '../../../../core/widgets/recall_surfaces.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../application/list_feedback_service.dart';
import '../../application/remediation_service.dart';
import '../../application/stats_service.dart';
import '../../data/local_review_store.dart';
import '../../data/recall_api.dart';
import '../../domain/concept_attribution.dart';
import '../../domain/list_feedback.dart';
import '../../domain/stats_models.dart';
import 'primer_library_screen.dart';
import 'primer_screen.dart';
import '../widgets/remediation_rows.dart';

typedef _ReadData = ({
  List<ReviewLogEntry> reviewLog,
  Map<String, String> noteTags,
  List<ConceptNodeInfo> conceptNodes,
  List<ConceptPage> conceptPages,
  List<LocalRemediationItem> remediation,
});

typedef OpenReadingPrimer =
    Future<void> Function(ConceptPage page, List<ConceptNodeInfo> conceptNodes);

const kRecentReadingLimit = 5;

/// Recent concept reading with library results shown only while searching.
class ReadScreen extends StatefulWidget {
  final RecallApi api;
  final VoidCallback? onOpenSettings;
  final LocalReviewStore store;
  final OpenReadingPrimer? onOpenPrimer;
  final List<String> relatedNodeIds;
  final bool showHeader;
  final bool libraryFirst;
  final DateTime Function() clock;

  ReadScreen({
    super.key,
    required this.api,
    this.onOpenSettings,
    LocalReviewStore? store,
    this.onOpenPrimer,
    this.relatedNodeIds = const [],
    this.showHeader = true,
    this.libraryFirst = false,
    this.clock = DateTime.now,
  }) : store = store ?? LocalReviewStore();

  @override
  State<ReadScreen> createState() => ReadScreenState();
}

class ReadScreenState extends State<ReadScreen> {
  late final StatsService _service = StatsService(widget.api);
  late Future<_ReadData> _data;
  Map<String, ListFeedback> _feedbackByNode = const {};
  int _feedbackLoad = 0;
  // Keep the query when a failed refresh temporarily replaces the library.
  String _searchQuery = '';
  bool get _searching => _searchQuery.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    widget.store.completedRemediations.addListener(_onRead);
    _fetch();
  }

  void _onRead() => setState(_fetch);

  @override
  void didUpdateWidget(ReadScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store != oldWidget.store) {
      oldWidget.store.completedRemediations.removeListener(_onRead);
      widget.store.completedRemediations.addListener(_onRead);
    }
  }

  @override
  void dispose() {
    widget.store.completedRemediations.removeListener(_onRead);
    super.dispose();
  }

  void _fetch({bool refresh = false}) {
    final feedbackLoad = ++_feedbackLoad;
    _feedbackByNode = const {};
    _data = () async {
      final results = await Future.wait<Object>([
        _service.loadReviewLog(refresh: refresh),
        _service.loadNoteTags(refresh: refresh),
        _service.loadConceptNodes(refresh: refresh),
        _service.loadConceptPages(refresh: refresh),
        widget.store.remediationQueue(),
      ]);
      return (
        reviewLog: results[0] as List<ReviewLogEntry>,
        noteTags: results[1] as Map<String, String>,
        conceptNodes: results[2] as List<ConceptNodeInfo>,
        conceptPages: results[3] as List<ConceptPage>,
        remediation: results[4] as List<LocalRemediationItem>,
      );
    }();
    // Feedback is optional: a slow transport or local store must never hold
    // the reading content on its loading screen. Ignore superseded loads.
    unawaited(
      _data
          .then((data) async {
            final feedback = await ListFeedbackService(
              api: widget.api,
              store: widget.store,
            ).load(noteTags: data.noteTags, reviewLog: data.reviewLog);
            if (mounted && feedbackLoad == _feedbackLoad) {
              setState(() => _feedbackByNode = feedback);
            }
          })
          .catchError((_) {}),
    );
  }

  /// Tab revisits reuse fresh shared data; pull-to-refresh forces a network
  /// read.
  Future<void> reload({bool refresh = false}) async {
    setState(() => _fetch(refresh: refresh));
    await _data.catchError(
      (_) => (
        reviewLog: <ReviewLogEntry>[],
        noteTags: <String, String>{},
        conceptNodes: <ConceptNodeInfo>[],
        conceptPages: <ConceptPage>[],
        remediation: <LocalRemediationItem>[],
      ),
    );
  }

  Future<void> _openPrimer(
    ConceptPage page,
    List<ConceptNodeInfo> conceptNodes,
  ) async {
    unawaited(widget.store.primerOpened(page.nodeId));
    final openPrimer = widget.onOpenPrimer;
    if (openPrimer != null) {
      await openPrimer(page, conceptNodes);
    } else {
      await Navigator.of(context).push(
        buildRecallPageRoute<void>(
          nativeIos: recallRunsAsNativeIos(),
          builder: (_) => PrimerScreen(page: page, conceptNodes: conceptNodes),
        ),
      );
    }
  }

  /// The Read tab searches by default; this opens the complete library list.
  /// A reading companion closes the list and shows the choice in its pane.
  Future<void> _browseAll(_ReadData data) => Navigator.of(context).push(
    buildRecallPageRoute<void>(
      nativeIos: recallRunsAsNativeIos(),
      builder: (routeContext) => PrimerLibraryScreen(
        store: widget.store,
        pages: data.conceptPages,
        conceptNodes: data.conceptNodes,
        feedbackByNode: _feedbackByNode,
        onOpenPrimer: widget.onOpenPrimer == null
            ? null
            : (page) {
                Navigator.of(routeContext).pop();
                unawaited(_openPrimer(page, data.conceptNodes));
              },
      ),
    ),
  );

  Widget? _header(BuildContext context) => widget.showHeader
      ? RecallTabHeader(title: 'Read', onOpenSettings: widget.onOpenSettings)
      : null;

  @override
  Widget build(BuildContext context) => RefreshIndicator(
    onRefresh: () => reload(refresh: true),
    child: FutureBuilder<_ReadData>(
      future: _data,
      builder: (context, snapshot) {
        final header = _header(context);
        late final Widget content;
        if (snapshot.connectionState != ConnectionState.done &&
            !snapshot.hasData) {
          content = _ReadLoading(
            header: header,
            libraryFirst: widget.libraryFirst,
            hasRelatedPages: widget.relatedNodeIds.isNotEmpty,
          );
        } else if (snapshot.hasError || !snapshot.hasData) {
          content = ListView(
            key: const ValueKey('read_error'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(vertical: HsSpace.relatedLines),
            children: [
              ?header,
              const SizedBox(height: HsSpace.betweenSections),
              const RecallStatePanel(
                icon: Icons.cloud_off_outlined,
                title: 'Could not load reading',
                message: 'Try loading your primers again.',
              ),
              const SizedBox(height: HsSpace.titleToContent),
              Center(
                child: TextButton.icon(
                  key: const Key('recall_read_retry'),
                  onPressed: () => unawaited(reload(refresh: true)),
                  icon: const Icon(Icons.refresh, size: HsHeader.iconSize),
                  label: const Text('Try again'),
                ),
              ),
            ],
          );
        } else {
          final data = snapshot.data!;
          final now = widget.clock();
          final todayPages = ConceptAttribution.recentConceptPages(
            reviewLog: data.reviewLog,
            noteTags: data.noteTags,
            conceptPages: data.conceptPages,
            today: now,
          );
          final rereadPages = visibleRemediationPages(
            queue: data.remediation,
            conceptNodes: data.conceptNodes,
            conceptPages: data.conceptPages,
          );
          // Attribution groups by day, then title. Order the displayed rows by
          // their latest review time without changing shared attribution rules.
          final lastReviewed = <String, DateTime>{};
          final tomorrow = DateTime(now.year, now.month, now.day + 1);
          for (final review in data.reviewLog) {
            if (review.guid == null || !review.at.isBefore(tomorrow)) continue;
            for (final nodeId in ConceptAttribution.nodeTags(
              data.noteTags[review.guid],
            )) {
              final previous = lastReviewed[nodeId];
              if (previous == null || review.at.isAfter(previous)) {
                lastReviewed[nodeId] = review.at;
              }
            }
          }
          final newestPages = [...todayPages]
            ..sort((a, b) {
              final byReview = lastReviewed[b.nodeId]!.compareTo(
                lastReviewed[a.nodeId]!,
              );
              return byReview != 0 ? byReview : a.title.compareTo(b.title);
            });
          final recentRereadPages = rereadPages
              .take(kRecentReadingLimit)
              .toList();
          final recentTodayPages = newestPages
              .where((page) => !recentRereadPages.contains(page))
              .take(kRecentReadingLimit - recentRereadPages.length)
              .toList();
          final pageByNode = {
            for (final page in data.conceptPages) page.nodeId: page,
          };
          final relatedPages = [
            for (final id in widget.relatedNodeIds) ?pageByNode[id],
          ];
          final chatPages = ConceptAttribution.recentChatPages(
            conceptPages: data.conceptPages,
            now: now,
          );
          final library = Column(
            key: const Key('recall_read_library'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const HouseSectionLabel('Library'),
              const SizedBox(height: HsSpace.titleToContent),
              PrimerLibraryContent(
                pages: data.conceptPages,
                feedbackByNode: _feedbackByNode,
                initialQuery: _searchQuery,
                collapsedBrowse: true,
                conceptNodes: data.conceptNodes,
                browseExcludedNodeIds: {
                  for (final page in relatedPages) page.nodeId,
                  for (final page in todayPages) page.nodeId,
                  for (final page in rereadPages) page.nodeId,
                  for (final page in chatPages) page.nodeId,
                },
                onOpenPrimer: (page) =>
                    unawaited(_openPrimer(page, data.conceptNodes)),
                onBrowseAll: () => unawaited(_browseAll(data)),
                onQueryChanged: (query) {
                  final searching = query.trim().isNotEmpty;
                  final wasSearching = _searching;
                  _searchQuery = query;
                  if (searching != wasSearching) setState(() {});
                },
              ),
            ],
          );
          content = ListView(
            key: const ValueKey('read_content'),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(
              top: HsSpace.relatedLines,
              bottom: HsSpace.betweenSections,
            ),
            children: [
              if (header != null) ...[
                header,
                const SizedBox(height: (6 * HsSpace.grid)),
              ],
              if (relatedPages.isNotEmpty && !_searching) ...[
                const HouseSectionLabel('For this card'),
                const SizedBox(height: HsSpace.titleToContent),
                RecallListGroup(
                  key: const Key('recall_read_related'),
                  children: [
                    for (final page in relatedPages)
                      PrimerRow(
                        page: page,
                        feedback: _feedbackByNode[page.nodeId],
                        onTap: () =>
                            unawaited(_openPrimer(page, data.conceptNodes)),
                      ),
                  ],
                ),
                const SizedBox(height: HsSpace.betweenSections),
              ],
              if (widget.libraryFirst) ...[
                library,
                const SizedBox(height: HsSpace.betweenSections),
              ],
              Visibility(
                visible: !_searching,
                maintainState: true,
                child: Column(
                  key: const Key('recall_read_today_hero'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (chatPages.isNotEmpty) ...[
                      const HouseSectionLabel('From your chats'),
                      const SizedBox(height: HsSpace.titleToContent),
                      RecallListGroup(
                        key: const Key('recall_read_chats'),
                        children: [
                          for (final page in chatPages)
                            PrimerRow(
                              page: page,
                              feedback: _feedbackByNode[page.nodeId],
                              onTap: () => unawaited(
                                _openPrimer(page, data.conceptNodes),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: HsSpace.betweenSections),
                    ],
                    const HouseSectionLabel('Recent reading'),
                    const SizedBox(height: HsSpace.titleToContent),
                    if (recentRereadPages.isNotEmpty)
                      RemediationRows(
                        pages: recentRereadPages,
                        feedbackByNode: _feedbackByNode,
                        onTap: (page) =>
                            unawaited(_openPrimer(page, data.conceptNodes)),
                      ),
                    if (recentTodayPages.isEmpty && recentRereadPages.isEmpty)
                      const Text(
                        'No recent reading yet.',
                        style: TextStyle(color: HsColors.textMuted),
                      ),
                    if (recentTodayPages.isNotEmpty)
                      RecallListGroup(
                        // Below Reread rows the list continues their last
                        // rule instead of drawing a second one.
                        top: recentRereadPages.isEmpty,
                        children: [
                          for (final page in recentTodayPages)
                            PrimerRow(
                              page: page,
                              feedback: _feedbackByNode[page.nodeId],
                              onTap: () => unawaited(
                                _openPrimer(page, data.conceptNodes),
                              ),
                            ),
                        ],
                      ),
                    const SizedBox(height: HsSpace.betweenSections),
                  ],
                ),
              ),
              if (!widget.libraryFirst) library,
            ],
          );
        }
        return RecallContentSwap(child: content);
      },
    ),
  );
}

class _ReadLoading extends StatelessWidget {
  final Widget? header;
  final bool libraryFirst;
  final bool hasRelatedPages;

  const _ReadLoading({
    required this.header,
    required this.libraryFirst,
    required this.hasRelatedPages,
  });

  @override
  Widget build(BuildContext context) {
    const library = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HouseSectionLabel('Library'),
        SizedBox(height: HsSpace.titleToContent),
        Material(
          color: Colors.transparent,
          child: TextField(
            key: Key('recall_primer_search'),
            enabled: false,
            decoration: InputDecoration(
              hintText: 'Find a concept',
              prefixIcon: Icon(Icons.search, size: 20),
            ),
          ),
        ),
      ],
    );
    return ListView(
      key: const ValueKey('read_loading'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(
        top: HsSpace.relatedLines,
        bottom: HsSpace.betweenSections,
      ),
      children: [
        if (header case final header?) ...[
          header,
          const SizedBox(height: (6 * HsSpace.grid)),
        ],
        Semantics(
          label: 'Loading primers',
          liveRegion: true,
          excludeSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasRelatedPages) ...[
                const HouseSectionLabel('For this card'),
                const SizedBox(height: HsSpace.titleToContent),
                const RecallListGroup(children: [_ReadSkeletonRow()]),
                const SizedBox(height: HsSpace.betweenSections),
              ],
              if (libraryFirst) ...[
                library,
                const SizedBox(height: HsSpace.betweenSections),
              ],
              const HouseSectionLabel('Recent reading'),
              const SizedBox(height: HsSpace.titleToContent),
              const RecallListGroup(
                key: Key('recall_read_skeleton_rows'),
                children: [
                  _ReadSkeletonRow(),
                  _ReadSkeletonRow(widthFactor: 0.8),
                  _ReadSkeletonRow(widthFactor: 0.5),
                ],
              ),
              const SizedBox(height: HsSpace.betweenSections),
              if (!libraryFirst) library,
            ],
          ),
        ),
      ],
    );
  }
}

/// Static placeholders use the reading rows' height and the theme's type scale.
class _ReadSkeletonRow extends StatelessWidget {
  final double widthFactor;

  const _ReadSkeletonRow({this.widthFactor = 0.65});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 60),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: (3 * HsSpace.grid)),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: widthFactor,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: HsColors.raised,
              borderRadius: BorderRadius.circular(HsSpace.relatedLines),
            ),
            child: Text(' ', style: Theme.of(context).textTheme.bodyMedium),
          ),
        ),
      ),
    ),
  );
}
