import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../domain/cloze.dart';
import '../domain/inline_html.dart';
import 'models.dart';

typedef CardSearchHit = ({
  ReviewCard card,
  String deck,
  String front,
  String match,
});

class CardSearchIndex {
  CardSearchIndex._(this._owner, this._cards);

  static const maxResults = 60;
  final String _owner;
  final List<_SearchableCard> _cards;

  static Future<CardSearchIndex> build(String owner, List<String> snapshots) =>
      compute(_build, (owner: owner, snapshots: snapshots));

  static Future<CardSearchIndex> _build(
    ({String owner, List<String> snapshots}) input,
  ) async {
    final snapshots = <({DateTime? saved, Map<String, dynamic> data})>[];
    for (final raw in input.snapshots) {
      // Web has no Dart worker isolate. Process one snapshot at a time and
      // give the browser a chance to render while building the text index.
      if (kIsWeb) await Future<void>.delayed(Duration.zero);
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        snapshots.add((
          saved: DateTime.tryParse(data['savedAt']?.toString() ?? ''),
          data: data,
        ));
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    snapshots.sort((a, b) => (b.saved ?? epoch).compareTo(a.saved ?? epoch));
    // A complete empty catalog is authoritative too. Older per-deck
    // snapshots still contribute cards, but can never reintroduce a deck.
    Map<int, String>? catalog;
    for (final snapshot in snapshots) {
      final rows = snapshot.data['decks'];
      if (rows is! List) continue;
      final candidate = <int, String>{};
      for (final row in rows.whereType<Map<String, dynamic>>()) {
        final id = row['deck_id'];
        final name = row['name'];
        if (id is num && name is String) {
          candidate[id.toInt()] = name.replaceAll('::', ' › ');
        }
      }
      if (candidate.length == rows.length) {
        catalog = candidate;
        break;
      }
    }

    final seen = <int>{};
    final cards = <_SearchableCard>[];
    var records = 0;
    for (final snapshot in snapshots) {
      final queue = snapshot.data['queue'];
      if (queue is! List) continue;
      for (final row in queue.whereType<Map<String, dynamic>>()) {
        if (kIsWeb && records++ % 200 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        final id = row['id'];
        if (id is! num || seen.contains(id.toInt())) continue;
        try {
          final card = ReviewCard.fromJson(row);
          seen.add(card.id);
          final deck = catalog?[card.deckId];
          if (catalog != null && deck == null) continue;
          cards.add(_SearchableCard(card, deck ?? ''));
        } on TypeError {
          // A corrupt cache row does not hide the rest of the local library.
          continue;
        }
      }
    }
    return CardSearchIndex._(input.owner, cards);
  }

  /// Cards that say [query] just as he typed it, questions before answers.
  /// When none does, those that have each of its words somewhere.
  List<CardSearchHit> find(String owner, String query) {
    if (owner != _owner) return const [];
    final words = SearchWords(query);
    if (words.isEmpty) return const [];
    final asked = <CardSearchHit>[], answered = <CardSearchHit>[];
    CardSearchHit hit(_SearchableCard card, String match) =>
        (card: card.card, deck: card.deck, front: card.front, match: match);
    for (final card in _cards) {
      if (card.foldedFront.contains(words.phrase)) {
        asked.add(hit(card, card.front));
        if (asked.length == maxResults) return asked;
      } else if (answered.length < maxResults &&
          card.foldedBack.contains(words.phrase)) {
        answered.add(hit(card, card.back));
      }
    }
    if (asked.isEmpty && answered.isEmpty && words.words.length > 1) {
      for (final card in _cards) {
        if (words.allIn(card.foldedFront)) {
          asked.add(hit(card, card.front));
          if (asked.length == maxResults) return asked;
        } else if (answered.length < maxResults &&
            words.allIn(card.foldedFront, card.foldedBack)) {
          answered.add(hit(card, card.back));
        }
      }
    }
    return [...asked, ...answered.take(maxResults - asked.length)];
  }
}

/// What he typed, ready to be looked for.
class SearchWords {
  SearchWords(String query) : this._(foldCardSearchText(query));
  SearchWords._(this.phrase)
    : words = phrase.isEmpty ? const [] : phrase.split(' ').toSet().toList();

  final String phrase;
  final List<String> words;

  bool get isEmpty => words.isEmpty;

  /// Whether each word is in [folded] or in [other].
  bool allIn(String folded, [String other = '']) =>
      words.every((word) => folded.contains(word) || other.contains(word));

  /// How many of the words are in [folded].
  int countIn(String folded) => words.where(folded.contains).length;
}

final _space = RegExp(r'\s+');
final _marks = RegExp(r'\p{M}', unicode: true);
final _nonAscii = RegExp(r'[^\x00-\x7F]');

String foldCardSearchText(String text) {
  final lower = text.toLowerCase();
  final folded = _nonAscii.hasMatch(lower)
      ? unicode.nfd(lower).replaceAll(_marks, '')
      : lower;
  return folded.replaceAll(_space, ' ').trim();
}

/// The words a card shows, without its markup.
String cardSearchText(String html) {
  String clozeText(ClozeNode node) => switch (node) {
    ClozeText(:final text) => text,
    ClozeDeletion(:final content) => content.map(clozeText).join(),
  };
  final body = isCloze(html) ? parseCloze(html).map(clozeText).join() : html;
  return parseInlineHtml(body)
      .map(
        (node) => switch (node) {
          HtmlText(:final text) => text,
          HtmlBreak() => ' ',
          HtmlImage() => '',
        },
      )
      .join()
      .replaceAll(_space, ' ')
      .trim();
}

class _SearchableCard {
  _SearchableCard(this.card, this.deck)
    : front = cardSearchText(card.front),
      back = cardSearchText(card.back) {
    foldedFront = foldCardSearchText(front);
    foldedBack = foldCardSearchText(back);
  }

  final ReviewCard card;
  final String deck;
  final String front;
  final String back;
  late final String foldedFront;
  late final String foldedBack;
}
