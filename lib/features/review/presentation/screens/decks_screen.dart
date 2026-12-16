import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/widgets/recall_content_swap.dart';
import '../../../../core/widgets/recall_surfaces.dart';
import '../../application/review_controller.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/offline_deck_counts.dart';
import '../../data/recall_api.dart';
import '../../../settings/application/recall_prefs_controller.dart';
import '../../../settings/domain/recall_prefs.dart';

/// Open the automatic stream or one explicit deck, with per-deck due/new
/// counts. Tapping starts that session and jumps to the Study tab.
class DecksScreen extends StatefulWidget {
  final ReviewController controller;
  final RecallApi api;
  final VoidCallback? onOpenSettings;
  final LocalReviewStore? store;
  final void Function(int? deckId) onStudyDeck;
  final VoidCallback? onSearchCards;

  /// Daily new-card limits. New counts never show more than a session would
  /// actually introduce; without prefs the app defaults apply.
  final RecallPrefsController? prefs;

  const DecksScreen({
    super.key,
    required this.controller,
    required this.api,
    this.onOpenSettings,
    this.store,
    required this.onStudyDeck,
    this.onSearchCards,
    this.prefs,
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
  static const _optionalKey = 'recall_optional_decks_expanded';
  bool? _optionalExpanded;

  Future<void> _restoreOptional() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (mounted &&
          _optionalExpanded == null &&
          prefs.getBool(_optionalKey) == true) {
        setState(() => _optionalExpanded = true);
      }
    } catch (_) {
      // This visual preference must never block the deck list.
    }
  }

  Future<void> _rememberOptional(bool expanded) async {
    _optionalExpanded = expanded;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_optionalKey, expanded);
    } catch (_) {
      // Keep the current choice for this visit.
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_restoreOptional());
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
                        RecallTabHeader(
                          title: 'Decks',
                          onOpenSettings: widget.onOpenSettings,
                        ),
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
                          ListenableBuilder(
                            listenable: widget.controller,
                            builder: (context, _) {
                              final hero = _heroCounts(totalDue, totalNew);
                              return _automaticHero(
                                due: hero.due,
                                neu: hero.neu,
                                onTap: () => widget.onStudyDeck(null),
                              );
                            },
                          ),
                        if (query.isEmpty && decks.isEmpty)
                          Padding(
                            key: const ValueKey('recall_decks_empty'),
                            padding: const EdgeInsets.only(
                              top: (6 * HsSpace.grid),
                            ),
                            child: Text(
                              'No decks yet. Decks you make in Anki show up '
                              'here after they sync.',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: HsColors.textMuted),
                            ),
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
                    _deckGroup(coreDecks, counts, bySubject: query.isEmpty),
                  ],
                  if (optionalDecks.isNotEmpty)
                    _OptionalDecks(
                      key: ValueKey((
                        query.isNotEmpty,
                        _optionalExpanded == true,
                      )),
                      searching: query.isNotEmpty,
                      initiallyExpanded:
                          query.isNotEmpty || _optionalExpanded == true,
                      count: optionalDecks.length,
                      onExpansionChanged: (expanded) {
                        if (query.isEmpty) {
                          unawaited(_rememberOptional(expanded));
                        }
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
    // Known zero counts mean a session would open on "All caught up" at
    // once, so the button rests instead of bouncing back to Study.
    final nothingToReview = due == 0 && neu == 0;
    final start = nothingToReview ? null : onTap;
    return KeyedSubtree(
      key: const Key('recall_deck_row_Automatic review'),
      child: RecallHeroPanel(
        key: const Key('recall_deck_hero'),
        onTap: start,
        semanticsLabel: nothingToReview
            ? 'Automatic review, nothing to review right now'
            : 'Start automatic review',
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
            FilledButton(
              onPressed: start,
              child: Text(
                nothingToReview
                    ? 'Nothing to review right now'
                    : 'Start review',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sliverBox(Widget child) => SliverToBoxAdapter(child: child);

  /// Study and the automatic-review card read the same numbers: while the
  /// automatic session is open its queue is the count, and otherwise the
  /// server totals with new cards capped at the daily limit. Unknown server
  /// counts stay unknown.
  ({int? due, int? neu}) _heroCounts(int? serverDue, int? serverNew) {
    final state = widget.controller.state;
    // A failed count read stays unknown here too, never a queue-derived zero.
    if (serverDue == null || serverNew == null) {
      return (due: null, neu: null);
    }
    if (state.deckFilter == null &&
        !state.loading &&
        state.error == null &&
        state.current != null) {
      return (due: state.dueRemaining, neu: state.newRemaining);
    }
    return (due: serverDue, neu: _capNew(serverNew, null));
  }

  RecallPrefs get _prefs => widget.prefs?.value ?? const RecallPrefs();

  int? _capNew(int? neu, int? deckId) =>
      neu == null ? null : math.min(neu, _prefs.newLimitForDeck(deckId));

  Widget _deckGroup(
    List<DeckRow> decks,
    Map<int, ({int due, int neu})>? counts, {
    bool bySubject = false,
  }) {
    final items = bySubject
        ? _bySubject(decks)
        : [for (final d in decks) (header: null, deck: d, title: null)];
    final indices = {
      for (var index = 0; index < items.length; index++)
        if (items[index].deck case final deck?) deck.deckId: index,
    };
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          final item = items[index];
          final deck = item.deck;
          if (deck == null) {
            return Padding(
              key: ValueKey('recall_deck_subject_${item.header}'),
              padding: EdgeInsets.only(
                top: index == 0 ? 0 : HsSpace.titleToContent,
                bottom: HsSpace.relatedLines,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  item.header!,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            );
          }
          final lastInGroup =
              index == items.length - 1 || items[index + 1].deck == null;
          return Container(
            key: ValueKey(deck.deckId),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: HsColors.rule),
                bottom: lastInGroup
                    ? const BorderSide(color: HsColors.rule)
                    : BorderSide.none,
              ),
            ),
            child: _tile(
              label: deck.name.replaceAll('::', '  ›  '),
              title: item.title,
              due: counts == null ? null : counts[deck.deckId]?.due ?? 0,
              neu: counts == null
                  ? null
                  : _capNew(counts[deck.deckId]?.neu ?? 0, deck.deckId),
              onTap: () => widget.onStudyDeck(deck.deckId),
            ),
          );
        },
        childCount: items.length,
        findChildIndexCallback: (key) =>
            key is ValueKey<int> ? indices[key.value] : null,
      ),
    );
  }

  /// Subjects (the first part of a deck name) in alphabetical order, each
  /// with a heading and its decks in natural order (Module 2 before 10).
  /// Display order only; deck identity and counts are unchanged.
  static List<({String? header, DeckRow? deck, String? title})> _bySubject(
    List<DeckRow> decks,
  ) {
    final subjects = <String, List<DeckRow>>{};
    for (final deck in decks) {
      final subject = deck.name.split('::').first.trim();
      subjects.putIfAbsent(subject, () => []).add(deck);
    }
    final names = subjects.keys.toList()..sort(_naturalCompare);
    return [
      for (final name in names)
        ...() {
          final group = subjects[name]!
            ..sort((a, b) => _naturalCompare(a.name, b.name));
          final nested = group.any((deck) => deck.name.contains('::'));
          return [
            if (nested) (header: name, deck: null, title: null),
            for (final deck in group)
              (
                header: null,
                deck: deck,
                title: nested && deck.name.contains('::')
                    ? deck.name
                          .substring(deck.name.indexOf('::') + 2)
                          .replaceAll('::', '  ›  ')
                    : null,
              ),
          ];
        }(),
    ];
  }

  static final _digits = RegExp(r'(\d+)');

  static int _naturalCompare(String a, String b) {
    final left = a.toLowerCase().split(_digits);
    final right = b.toLowerCase().split(_digits);
    final leftNumbers = _digits
        .allMatches(a)
        .map((m) => int.parse(m[0]!))
        .toList();
    final rightNumbers = _digits
        .allMatches(b)
        .map((m) => int.parse(m[0]!))
        .toList();
    for (var i = 0; i < math.max(left.length, right.length); i++) {
      if (i >= left.length) return -1;
      if (i >= right.length) return 1;
      final text = left[i].compareTo(right[i]);
      if (text != 0) return text;
      if (i < leftNumbers.length && i < rightNumbers.length) {
        final number = leftNumbers[i].compareTo(rightNumbers[i]);
        if (number != 0) return number;
      }
    }
    return a.compareTo(b);
  }

  void _setQuery(String value) => setState(() => _query = value);

  Widget _tile({
    required String label,
    String? title,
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
            title: title ?? label,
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
