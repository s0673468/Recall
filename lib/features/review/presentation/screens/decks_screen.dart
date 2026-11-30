import 'dart:async';

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/widgets/recall_content_swap.dart';
import '../../../../core/widgets/recall_surfaces.dart';
import '../../application/review_controller.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/offline_deck_counts.dart';
import '../../data/recall_api.dart';

/// Open the automatic stream or one explicit deck, with per-deck due/new
/// counts. Tapping starts that session and jumps to the Study tab.
class DecksScreen extends StatefulWidget {
  final ReviewController controller;
  final RecallApi api;
  final LocalReviewStore? store;
  final void Function(int? deckId) onStudyDeck;
  final VoidCallback? onSearchCards;

  const DecksScreen({
    super.key,
    required this.controller,
    required this.api,
    this.store,
    required this.onStudyDeck,
    this.onSearchCards,
  });

  @override
  State<DecksScreen> createState() => DecksScreenState();
}

class DecksScreenState extends State<DecksScreen> {
  late Future<Map<int, ({int due, int neu})>> _counts;
  late List<DeckRow> _countDecks;
  late int _pendingSync;
  OfflineDeckCounts? _offlineCounts;

  void _bindCounts() {
    final store = widget.store;
    _offlineCounts = store == null
        ? null
        : OfflineDeckCounts(api: widget.api, store: store);
  }

  Future<Map<int, ({int due, int neu})>> _loadCounts({
    bool tryServer = false,
  }) =>
      _offlineCounts?.load(
        offline: widget.controller.state.offline && !tryServer,
      ) ??
      widget.api.fetchDeckCounts();
  final _searchController = TextEditingController();
  String _query = '';
  bool _optionalExpanded = false;

  @override
  void initState() {
    super.initState();
    _bindCounts();
    _counts = _loadCounts();
    _countDecks = widget.controller.state.decks;
    _pendingSync = widget.controller.state.pendingSync;
    widget.controller.addListener(_onDecksChanged);
  }

  @override
  void didUpdateWidget(covariant DecksScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onDecksChanged);
      widget.controller.addListener(_onDecksChanged);
    }
    if (oldWidget.api != widget.api || oldWidget.store != widget.store) {
      _bindCounts();
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.store != widget.store ||
        oldWidget.api != widget.api ||
        !identical(_countDecks, widget.controller.state.decks)) {
      _onDecksChanged(force: true);
    }
  }

  void _onDecksChanged({bool force = false}) {
    final state = widget.controller.state;
    final decks = state.decks;
    final drained = state.pendingSync < _pendingSync;
    final localChange =
        widget.store != null && state.pendingSync != _pendingSync;
    _pendingSync = state.pendingSync;
    if (!force && !drained && !localChange && identical(_countDecks, decks)) {
      return;
    }
    final decksChanged = !identical(_countDecks, decks);
    _countDecks = decks;
    // Loads publish a refreshed deck list; local reviews and outbox drains
    // change counts too, including while the server is unavailable.
    // Refresh these while unrelated ticks stay free.
    // FutureBuilder presents failures, so this notification listener must also
    // consume reload's error rather than leaking an unhandled async failure.
    unawaited(
      reload(
        tryServer: drained || force || decksChanged,
      ).catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onDecksChanged);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> reload({bool tryServer = true}) async {
    setState(() {
      _counts = _loadCounts(tryServer: tryServer);
    });
    await _counts;
  }

  @override
  Widget build(BuildContext context) {
    // The outer selector rebuilds only for deck-list replacements. Counts
    // refresh independently after loads and outbox drains.
    return ListenableSelector<List<DeckRow>>(
      listenable: widget.controller,
      select: () => widget.controller.state.decks,
      builder: (context) {
        final decks = widget.controller.state.decks;
        final automaticDeckIds = automaticReviewDeckIds(decks);
        final query = _query.trim().toLowerCase().replaceAll('::', ' ');
        final matches = decks.where(
          (deck) =>
              deck.name.replaceAll('::', ' ').toLowerCase().contains(query),
        );
        final coreDecks = matches
            .where((deck) => automaticDeckIds.contains(deck.deckId))
            .toList();
        final optionalDecks = matches
            .where((deck) => !automaticDeckIds.contains(deck.deckId))
            .toList();
        return RefreshIndicator(
          onRefresh: reload,
          child: FutureBuilder<Map<int, ({int due, int neu})>>(
            future: _counts,
            builder: (context, snap) {
              final counts = snap.data;
              final totalDue = counts?.entries.fold(
                0,
                (total, entry) =>
                    total +
                    (automaticDeckIds.contains(entry.key)
                        ? entry.value.due
                        : 0),
              );
              final totalNew = counts?.entries.fold(
                0,
                (total, entry) =>
                    total +
                    (automaticDeckIds.contains(entry.key)
                        ? entry.value.neu
                        : 0),
              );
              return CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  _sliverBox(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: HsSpace.titleToContent),
                        const HousePageHeader(title: 'Decks'),
                        const SizedBox(height: (6 * HsSpace.grid)),
                        TextField(
                          key: const Key('recall_deck_search'),
                          controller: _searchController,
                          autocorrect: false,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: 'Find a deck',
                            prefixIcon: const Icon(
                              Icons.search,
                              size: HsHeader.iconSize,
                            ),
                            suffixIcon: query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Clear search',
                                    onPressed: () {
                                      _searchController.clear();
                                      _setQuery('');
                                    },
                                    icon: const Icon(
                                      Icons.close,
                                      size: HsHeader.iconSize,
                                    ),
                                  ),
                          ),
                          onChanged: _setQuery,
                        ),
                        if (widget.onSearchCards != null)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: widget.onSearchCards,
                              icon: const Icon(Icons.search),
                              label: const Text('Search cards'),
                            ),
                          ),
                        const SizedBox(height: (6 * HsSpace.grid)),
                        RecallContentSwap(
                          child: snap.hasError
                              ? _CountError(onRetry: _retry)
                              : snap.connectionState == ConnectionState.done
                              ? const SizedBox(
                                  key: ValueKey('deck_counts_ready'),
                                  height: HsSpace.titleToContent,
                                )
                              : const SizedBox(
                                  key: ValueKey('deck_counts_loading'),
                                  height: HsSpace.titleToContent,
                                  child: Align(
                                    alignment: Alignment.topCenter,
                                    child: LinearProgressIndicator(
                                      color: HsColors.textMuted,
                                      minHeight: HsProgress.height,
                                    ),
                                  ),
                                ),
                        ),
                        if (query.isEmpty)
                          _automaticHero(
                            due: totalDue,
                            neu: totalNew,
                            onTap: () => widget.onStudyDeck(null),
                          ),
                      ],
                    ),
                  ),
                  if (coreDecks.isNotEmpty) ...[
                    _sliverBox(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: (6 * HsSpace.grid)),
                          Text(
                            'Included in automatic review',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: (3 * HsSpace.grid)),
                        ],
                      ),
                    ),
                    _deckGroup(coreDecks, counts),
                  ],
                  if (optionalDecks.isNotEmpty)
                    _OptionalDecks(
                      key: ValueKey(query.isNotEmpty),
                      searching: query.isNotEmpty,
                      initiallyExpanded: query.isNotEmpty || _optionalExpanded,
                      count: optionalDecks.length,
                      onExpansionChanged: (expanded) {
                        if (query.isEmpty) _optionalExpanded = expanded;
                      },
                      sliver: _deckGroup(optionalDecks, counts),
                    ),
                  if (query.isNotEmpty && matches.isEmpty)
                    _sliverBox(
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: (6 * HsSpace.grid),
                        ),
                        child: Text(
                          'No matching decks.',
                          style: TextStyle(color: HsColors.textMuted),
                        ),
                      ),
                    ),
                  const SliverToBoxAdapter(
                    child: SizedBox(height: HsSpace.betweenSections),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _automaticHero({
    required int? due,
    required int? neu,
    required VoidCallback onTap,
  }) {
    final dueLabel = HouseFormat.count(due);
    final newLabel = HouseFormat.count(neu);
    return KeyedSubtree(
      key: const Key('recall_deck_row_Automatic review'),
      child: RecallHeroPanel(
        key: const Key('recall_deck_hero'),
        onTap: onTap,
        semanticsLabel: 'Start automatic review',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Automatic review',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: (3 * HsSpace.grid)),
            Text(
              'Your core decks · $dueLabel due · $newLabel new',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: HsColors.textMuted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: (6 * HsSpace.grid)),
            FilledButton(onPressed: onTap, child: const Text('Start review')),
          ],
        ),
      ),
    );
  }

  Widget _sliverBox(Widget child) => SliverToBoxAdapter(child: child);

  Widget _deckGroup(
    List<DeckRow> decks,
    Map<int, ({int due, int neu})>? counts,
  ) {
    final indices = {
      for (var index = 0; index < decks.length; index++)
        decks[index].deckId: index,
    };
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          final deck = decks[index];
          return Container(
            key: ValueKey(deck.deckId),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: HsColors.rule),
                bottom: index == decks.length - 1
                    ? const BorderSide(color: HsColors.rule)
                    : BorderSide.none,
              ),
            ),
            child: _tile(
              label: deck.name.replaceAll('::', '  ›  '),
              due: counts == null ? null : counts[deck.deckId]?.due ?? 0,
              neu: counts == null ? null : counts[deck.deckId]?.neu ?? 0,
              onTap: () => widget.onStudyDeck(deck.deckId),
            ),
          );
        },
        childCount: decks.length,
        findChildIndexCallback: (key) =>
            key is ValueKey<int> ? indices[key.value] : null,
      ),
    );
  }

  void _setQuery(String value) => setState(() => _query = value);

  Widget _tile({
    required String label,
    required int? due,
    required int? neu,
    required VoidCallback onTap,
  }) {
    final labels = [
      '${HouseFormat.count(due)} due',
      if (neu == null || neu > 0) '${HouseFormat.count(neu)} new',
    ];
    return KeyedSubtree(
      key: ValueKey('recall_deck_row_$label'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackCounts =
              constraints.maxWidth < 300 ||
              MediaQuery.textScalerOf(context).scale(14) > 18;
          final caption = Theme.of(
            context,
          ).textTheme.bodySmall!.copyWith(color: HsColors.textMuted);
          return RecallListRow(
            title: label,
            subtitleWidget: stackCounts
                ? SizedBox(
                    // Wrapped counts get the same two-line slot before and
                    // after loading, even when there are no new cards.
                    height:
                        MediaQuery.textScalerOf(
                          context,
                        ).scale(caption.fontSize!) *
                        caption.height! *
                        2,
                    child: SingleChildScrollView(
                      child: Text(labels.join(' · '), style: caption),
                    ),
                  )
                : null,
            trailing: stackCounts
                ? null
                : SizedBox(
                    // Reserve both the caption width and its two lines while
                    // counts load, including decks with no new cards.
                    width: MediaQuery.textScalerOf(context).scale(64),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (final label in [
                          labels.first,
                          labels.length > 1 ? labels.last : '',
                        ])
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: caption,
                          ),
                      ],
                    ),
                  ),
            onTap: onTap,
          );
        },
      ),
    );
  }

  void _retry() {
    setState(() {
      _counts = _loadCounts(tryServer: true);
    });
  }
}

/// The expansion state shares the optional section's lifecycle. Removing all
/// results or changing search mode recreates it just as the original tile did.
/// Its rows remain slivers in the screen's viewport instead of tile children.
class _OptionalDecks extends StatefulWidget {
  const _OptionalDecks({
    super.key,
    required this.searching,
    required this.initiallyExpanded,
    required this.count,
    required this.onExpansionChanged,
    required this.sliver,
  });

  final bool searching;
  final bool initiallyExpanded;
  final int count;
  final ValueChanged<bool> onExpansionChanged;
  final Widget sliver;

  @override
  State<_OptionalDecks> createState() => _OptionalDecksState();
}

class _OptionalDecksState extends State<_OptionalDecks> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    // The tile only holds the header now, so its expanded bottom border is
    // drawn after the rows, where the original tile's border sat.
    final tileTheme = ExpansionTileTheme.of(context);
    final expandedShape = tileTheme.shape;
    return SliverMainAxisGroup(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.only(top: HsSpace.betweenSections),
          sliver: SliverToBoxAdapter(
            child: ExpansionTile(
              expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
                  ? AnimationStyle.noAnimation
                  : null,
              key: ValueKey('recall_optional_decks_${widget.searching}'),
              initiallyExpanded: _expanded,
              shape: tileTheme.collapsedShape,
              onExpansionChanged: (expanded) {
                setState(() => _expanded = expanded);
                widget.onExpansionChanged(expanded);
              },
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: Row(
                children: [
                  const Expanded(child: Text('Optional curricula')),
                  const SizedBox(width: (3 * HsSpace.grid)),
                  Text(
                    '${widget.count}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_expanded) ...[
          widget.sliver,
          if (expandedShape is Border)
            SliverToBoxAdapter(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(bottom: expandedShape.bottom),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _CountError extends StatelessWidget {
  final VoidCallback onRetry;

  const _CountError({required this.onRetry});

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('deck_counts_error'),
    padding: const EdgeInsets.only(bottom: (3 * HsSpace.grid)),
    child: Row(
      children: [
        Expanded(
          child: Text(
            'Could not load deck counts.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        TextButton(onPressed: onRetry, child: const Text('Retry')),
      ],
    ),
  );
}
