import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../../settings/application/recall_prefs_controller.dart';
import '../../../settings/domain/recall_prefs.dart';
import '../../application/review_controller.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/offline_deck_counts.dart';
import '../../data/recall_api.dart';

typedef _DeckLine = ({String? subject, DeckRow? deck, String title});

/// Choose what to study: whatever Recall picks, or one deck. A deck with
/// nothing waiting is set softer; nothing here counts.
class DecksScreen extends StatefulWidget {
  final ReviewController controller;
  final RecallApi api;
  final LocalReviewStore? store;
  final void Function(int? deckId) onStudyDeck;

  /// Daily new-card limits, so a deck whose new cards are used up for today
  /// doesn't look as if it had some. The app defaults apply without them.
  final RecallPrefsController? prefs;

  const DecksScreen({
    super.key,
    required this.controller,
    required this.api,
    this.store,
    required this.onStudyDeck,
    this.prefs,
  });

  /// Below this many decks a search line is one more thing to look past.
  static const searchFrom = 12;

  @override
  State<DecksScreen> createState() => _DecksScreenState();
}

class _DecksScreenState extends State<DecksScreen> {
  final _query = TextEditingController();
  Map<int, ({int due, int neu})>? _counts;

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// Only decides which decks look quiet, so a failed read changes nothing.
  Future<void> _load() async {
    final store = widget.store;
    try {
      final counts = store == null
          ? await widget.api.fetchDeckCounts()
          : await OfflineDeckCounts(
              api: widget.api,
              store: store,
            ).load(offline: widget.controller.state.offline);
      if (mounted) setState(() => _counts = counts);
    } catch (_) {}
  }

  bool _quiet(DeckRow deck) {
    final counts = _counts;
    if (counts == null) return false;
    final count = counts[deck.deckId] ?? (due: 0, neu: 0);
    final limit = (widget.prefs?.value ?? const RecallPrefs()).newLimitForDeck(
      deck.deckId,
    );
    return count.due == 0 && math.min(count.neu, limit) == 0;
  }

  @override
  Widget build(BuildContext context) => BookLeaf(
    title: 'Choose a deck',
    child: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final palette = context.palette;
        final spread = BookLayout.isSpread(context);
        final state = widget.controller.state;
        final decks = state.decks;
        final query = _query.text.trim().toLowerCase().replaceAll('::', ' ');
        final found = [
          for (final deck in decks)
            if (deck.name.replaceAll('::', ' ').toLowerCase().contains(query))
              deck,
        ];
        final daily = automaticReviewDeckIds(decks);
        final extra = [
          for (final deck in found)
            if (!daily.contains(deck.deckId)) deck,
        ];
        final lines = <_DeckLine>[
          ..._bySubject([
            for (final deck in found)
              if (daily.contains(deck.deckId)) deck,
          ]),
          if (extra.isNotEmpty) ...[
            (subject: 'Only when you pick them', deck: null, title: ''),
            ..._bySubject(extra, headings: false),
          ],
        ];
        return BookSpread(
          top: 8,
          left: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BookEntry(
                key: const Key('recall_deck_row_automatic'),
                title: 'Let Recall choose',
                book: true,
                line: false,
                selected: state.deckFilter == null,
                onTap: () => widget.onStudyDeck(null),
              ),
              if (decks.length >= DecksScreen.searchFrom) ...[
                const SizedBox(height: 12),
                BookField(
                  fieldKey: const Key('recall_deck_search'),
                  controller: _query,
                  hint: 'Find a deck',
                  clearable: true,
                  action: TextInputAction.search,
                ),
              ],
            ],
          ),
          right: [
            if (lines.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: spread ? 0 : 20),
                  child: Text(
                    decks.isEmpty ? 'No decks yet.' : 'No deck with that name.',
                    style: RecallType.say(palette.soft),
                  ),
                ),
              )
            else
              SliverList.builder(
                itemCount: lines.length,
                itemBuilder: (context, index) {
                  final (:subject, :deck, :title) = lines[index];
                  if (deck == null) {
                    return BookLabel(
                      subject!,
                      top: index == 0 && spread ? 0 : 36,
                    );
                  }
                  final quiet = _quiet(deck);
                  return BookEntry(
                    key: ValueKey('recall_deck_row_${deck.deckId}'),
                    title: title,
                    book: true,
                    line: false,
                    quiet: quiet,
                    selected: state.deckFilter == deck.deckId,
                    semanticsLabel: quiet
                        ? '${_spoken(deck)}, nothing waiting'
                        : _spoken(deck),
                    onTap: () => widget.onStudyDeck(deck.deckId),
                  );
                },
              ),
          ],
        );
      },
    ),
  );

  static String _spoken(DeckRow deck) => deck.name.replaceAll('::', ', ');

  /// Subjects (the first part of a deck name) in alphabetical order, each with
  /// its decks in natural order (Module 2 before 10). Display order only.
  static List<_DeckLine> _bySubject(
    List<DeckRow> decks, {
    bool headings = true,
  }) {
    final subjects = <String, List<DeckRow>>{};
    for (final deck in decks) {
      final subject = deck.name.split('::').first.trim();
      (subjects[subject] ??= []).add(deck);
    }
    final names = subjects.keys.toList()..sort(_naturalCompare);
    final lines = <_DeckLine>[];
    for (final name in names) {
      final group = subjects[name]!
        ..sort((a, b) => _naturalCompare(a.name, b.name));
      final nested = group.any((deck) => deck.name.contains('::'));
      if (nested && headings) {
        lines.add((subject: name, deck: null, title: ''));
      }
      for (final deck in group) {
        final cut = nested ? deck.name.indexOf('::') : -1;
        lines.add((
          subject: null,
          deck: deck,
          title: (cut < 0 ? deck.name : deck.name.substring(cut + 2))
              .replaceAll('::', ': '),
        ));
      }
    }
    return lines;
  }

  static final _digits = RegExp(r'(\d+)');

  static int _naturalCompare(String a, String b) {
    final left = a.toLowerCase().split(_digits);
    final right = b.toLowerCase().split(_digits);
    List<int> numbers(String text) => [
      for (final match in _digits.allMatches(text)) int.parse(match[0]!),
    ];
    final leftNumbers = numbers(a), rightNumbers = numbers(b);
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
}
