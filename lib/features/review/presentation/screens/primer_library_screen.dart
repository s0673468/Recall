import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/recall_surfaces.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../../../theme/ui_tokens.dart';
import '../../application/list_feedback_service.dart';
import '../../application/stats_service.dart';
import '../../data/local_review_store.dart';
import '../../data/recall_api.dart';
import '../../domain/concept_attribution.dart';
import '../../domain/list_feedback.dart';
import '../../domain/stats_models.dart';
import '../widgets/list_feedback_indicator.dart';
import 'primer_screen.dart';

/// Read-only library of every available primer, ordered by concept module.
class PrimerLibraryScreen extends StatefulWidget {
  final List<ConceptPage> pages;
  final List<ConceptNodeInfo> conceptNodes;
  final ValueChanged<ConceptPage>? onOpenPrimer;
  final RecallApi? api;
  final LocalReviewStore? store;
  final List<ReviewLogEntry> reviewLog;
  final Map<String, ListFeedback> feedbackByNode;

  const PrimerLibraryScreen({
    super.key,
    required this.pages,
    required this.conceptNodes,
    this.onOpenPrimer,
    this.api,
    this.store,
    this.reviewLog = const [],
    this.feedbackByNode = const {},
  });

  @override
  State<PrimerLibraryScreen> createState() => _PrimerLibraryScreenState();
}

class _PrimerLibraryScreenState extends State<PrimerLibraryScreen> {
  late final Future<Map<String, ListFeedback>>? _feedback = _loadFeedback();

  Future<Map<String, ListFeedback>>? _loadFeedback() {
    final api = widget.api;
    if (api == null) return null;
    return () async {
      final tags = await StatsService(api).loadNoteTags();
      return ListFeedbackService(
        api: api,
        store: widget.store ?? LocalReviewStore(),
      ).load(noteTags: tags, reviewLog: widget.reviewLog);
    }().catchError((_) => <String, ListFeedback>{});
  }

  Widget _library(Map<String, ListFeedback> feedback) =>
      PrimerLibraryContent._owningViewport(
        pages: widget.pages,
        conceptNodes: widget.conceptNodes,
        feedbackByNode: feedback,
        onOpenPrimer:
            widget.onOpenPrimer ??
            (page) {
              widget.store?.primerOpened(page.nodeId);
              Navigator.of(context).push(
                buildRecallPageRoute<void>(
                  nativeIos: recallRunsAsNativeIos(),
                  builder: (_) => PrimerScreen(
                    page: page,
                    conceptNodes: widget.conceptNodes,
                  ),
                ),
              );
            },
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: HsColors.canvas,
    appBar: AppBar(title: const Text('Concept primers')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _feedback == null
              ? _library(widget.feedbackByNode)
              : FutureBuilder<Map<String, ListFeedback>>(
                  future: _feedback,
                  builder: (context, snapshot) =>
                      _library(snapshot.data ?? widget.feedbackByNode),
                ),
        ),
      ),
    ),
  );
}

/// The full library remains searchable even when the Read tab omits concepts
/// already shown above it from the default browse list.
class PrimerLibraryContent extends StatefulWidget {
  final List<ConceptPage> pages;
  final List<ConceptNodeInfo> conceptNodes;
  final Set<String> browseExcludedNodeIds;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<ConceptPage>? onOpenPrimer;
  final bool collapsedBrowse;

  /// Offered under an empty search when [collapsedBrowse] hides the list, so
  /// the whole library is reachable without knowing a concept's name.
  final VoidCallback? onBrowseAll;
  final String initialQuery;
  final Map<String, ListFeedback> feedbackByNode;
  final bool _ownsViewport;

  const PrimerLibraryContent({
    super.key,
    required this.pages,
    required this.conceptNodes,
    this.browseExcludedNodeIds = const {},
    this.onQueryChanged,
    this.onOpenPrimer,
    this.collapsedBrowse = false,
    this.onBrowseAll,
    this.initialQuery = '',
    this.feedbackByNode = const {},
  }) : _ownsViewport = false;

  const PrimerLibraryContent._owningViewport({
    required this.pages,
    required this.conceptNodes,
    this.onOpenPrimer,
    required this.feedbackByNode,
  }) : browseExcludedNodeIds = const {},
       onQueryChanged = null,
       collapsedBrowse = false,
       onBrowseAll = null,
       initialQuery = '',
       _ownsViewport = true;

  @override
  State<PrimerLibraryContent> createState() => _PrimerLibraryContentState();
}

class _PrimerLibraryContentState extends State<PrimerLibraryContent> {
  late final TextEditingController _searchController;
  final _searchFocus = FocusNode();
  late String _query;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery;
    _searchController = TextEditingController(text: _query);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _setQuery(String value) {
    setState(() => _query = value);
    widget.onQueryChanged?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final moduleByNode = {
      for (final node in widget.conceptNodes) node.nodeId: node.module,
    };
    final query = _query.trim().toLowerCase();
    final showResults = !widget.collapsedBrowse || query.isNotEmpty;
    final onBrowseAll = widget.onBrowseAll;
    final showBrowseAll =
        !showResults && onBrowseAll != null && widget.pages.isNotEmpty;
    final pages =
        widget.pages.where((page) {
          if (query.isEmpty) {
            return !widget.browseExcludedNodeIds.contains(page.nodeId);
          }
          final module = moduleByNode[page.nodeId] ?? '';
          return page.title.toLowerCase().contains(query) ||
              module.toLowerCase().contains(query);
        }).toList()..sort((a, b) {
          final moduleA = moduleByNode[a.nodeId] ?? '';
          final moduleB = moduleByNode[b.nodeId] ?? '';
          if (moduleA.isEmpty != moduleB.isEmpty) {
            return moduleA.isEmpty ? 1 : -1;
          }
          // Chat syntheses follow the curriculum modules.
          final chatA = moduleA == ConceptAttribution.chatModule;
          final chatB = moduleB == ConceptAttribution.chatModule;
          if (chatA != chatB) return chatA ? 1 : -1;
          if (chatA) return b.updatedAt.compareTo(a.updatedAt);
          final moduleOrder = moduleA.compareTo(moduleB);
          return moduleOrder == 0 ? a.title.compareTo(b.title) : moduleOrder;
        });

    final controls = Column(
      key: const ValueKey('recall_primer_library_controls'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.transparent,
          child: TextField(
            key: const Key('recall_primer_search'),
            controller: _searchController,
            focusNode: _searchFocus,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Find a concept',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      onPressed: () {
                        _searchController.clear();
                        _setQuery('');
                        _searchFocus.requestFocus();
                      },
                      icon: const Icon(Icons.close, size: 20),
                    ),
            ),
            onChanged: _setQuery,
          ),
        ),
        if (showResults) const SizedBox(height: (3 * HsSpace.grid)),
        if (showBrowseAll) ...[
          const SizedBox(height: HsSpace.relatedLines),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const Key('recall_read_browse_all'),
              // The label starts on the search field's edge; the theme's
              // minimum size keeps the 48 dp touch target.
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                alignment: AlignmentDirectional.centerStart,
              ),
              onPressed: onBrowseAll,
              child: Text(
                widget.pages.length == 1
                    ? 'Browse 1 concept'
                    : 'Browse all ${widget.pages.length} concepts',
              ),
            ),
          ),
        ],
      ],
    );
    final empty = Padding(
      padding: const EdgeInsets.symmetric(vertical: HsSpace.titleToContent),
      child: Text(
        query.isNotEmpty
            ? 'No primers match your search.'
            : widget.pages.isEmpty
            ? 'No primers available.'
            : 'All available primers are shown above.',
        style: const TextStyle(color: HsColors.textMuted),
      ),
    );
    PrimerRow buildRow(ConceptPage page) => PrimerRow(
      page: page,
      feedback: widget.feedbackByNode[page.nodeId],
      onTap: () => widget.onOpenPrimer != null
          ? widget.onOpenPrimer!(page)
          : Navigator.of(context).push(
              buildRecallPageRoute<void>(
                nativeIos: recallRunsAsNativeIos(),
                builder: (_) =>
                    PrimerScreen(page: page, conceptNodes: widget.conceptNodes),
              ),
            ),
    );

    Widget groupedRow(int index) {
      final page = pages[index];
      final module = moduleByNode[page.nodeId];
      if (module == null ||
          module.trim().isEmpty ||
          (index > 0 && moduleByNode[pages[index - 1].nodeId] == module)) {
        return buildRow(page);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: HsSpace.titleToContent),
            child: Semantics(header: true, child: HouseSectionLabel(module)),
          ),
          buildRow(page),
        ],
      );
    }

    if (widget._ownsViewport) {
      final rowIndices = {
        for (var index = 0; index < pages.length; index++)
          ValueKey('recall_primer_list_item_${pages[index].nodeId}'): index + 1,
      };
      // This builder owns the screen's viewport. A nested shrink-wrapped list
      // would still lay out every primer inside the outer scrolling child.
      return ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          recallPageMargin(context),
          HsSpace.relatedLines,
          recallPageMargin(context),
          HsSpace.betweenSections,
        ),
        itemCount: pages.isEmpty ? 2 : pages.length + 1,
        semanticChildCount: pages.length,
        addSemanticIndexes: false,
        findChildIndexCallback: (key) =>
            key == const ValueKey('recall_primer_library_controls')
            ? 0
            : rowIndices[key],
        itemBuilder: (context, index) {
          if (index == 0) return controls;
          if (pages.isEmpty) return empty;
          final page = pages[index - 1];
          return IndexedSemantics(
            key: ValueKey('recall_primer_list_item_${page.nodeId}'),
            index: index - 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (index == 1) const Divider(height: 1, color: HsColors.rule),
                groupedRow(index - 1),
                Divider(
                  height: 1,
                  color: index == pages.length ? HsColors.rule : HsColors.rule,
                ),
              ],
            ),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        controls,
        if (showResults)
          if (pages.isEmpty)
            empty
          else
            RecallListGroup(
              children: [for (var i = 0; i < pages.length; i++) groupedRow(i)],
            ),
      ],
    );
  }
}

class PrimerRow extends StatelessWidget {
  final ConceptPage page;
  final VoidCallback onTap;
  final ListFeedback? feedback;

  const PrimerRow({
    super.key,
    required this.page,
    required this.onTap,
    this.feedback,
  });

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: ValueKey('recall_primer_row_${page.nodeId}'),
    child: HouseRuledRow(
      chevron: true,
      title: page.title,
      trailing: feedback == null
          ? null
          : ListFeedbackIndicator(feedback: feedback!),
      onTap: onTap,
    ),
  );
}
