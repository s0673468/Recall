import 'package:flutter/material.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../data/card_search_index.dart';
import '../../domain/card_back.dart';
import 'card_face.dart';

/// A card found by a word: its whole question, set the way it is on its page,
/// with that word standing out. When the word is in the answer, the part of the
/// answer that has it follows.
class CardHit extends StatelessWidget {
  const CardHit({
    super.key,
    required this.hit,
    required this.query,
    required this.onTap,
  });

  final CardSearchHit hit;
  final String query;
  final VoidCallback onTap;

  static final _pictures = RegExp(r'<img\b[^>]*>', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final back = hit.match == hit.front ? null : _part();
    Widget face(String html, TextStyle style) => CardFace(
      html: markWord(html.replaceAll(_pictures, ''), query),
      hasLatex: hit.card.hasLatex,
      revealCloze: true,
      selectable: false,
      textAlign: TextAlign.start,
      tidy: true,
      // A fraction needs room between the lines.
      style: hit.card.hasLatex ? style.copyWith(height: 1.7) : style,
    );
    return Semantics(
      button: true,
      label: [
        hit.front.isEmpty ? 'Card' : hit.front,
        if (back != null) hit.match,
      ].join('. '),
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hit.front.isEmpty)
                Text(
                  'Card',
                  style: BookLayout.reading(
                    context,
                    RecallType.entry(palette.ink),
                  ),
                )
              else
                face(
                  hit.card.front,
                  BookLayout.reading(context, RecallType.entry(palette.ink)),
                ),
              if (back != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: face(
                    back,
                    BookLayout.reading(
                      context,
                      RecallType.excerpt(palette.soft),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Bold markup, and formulas, in which `<b` can be a smaller than.
  static final _bold = RegExp(
    r'(\\\(.+?\\\)|\\\[.+?\\\]|\$\$.+?\$\$)|</?(?:b|strong)\b[^>]*>',
    caseSensitive: false,
    dotAll: true,
  );

  /// The answer or the line below it, whichever has more of the words. Only
  /// the words themselves are bold here.
  String _part() {
    final words = SearchWords(query);
    int found(String html) =>
        words.countIn(foldCardSearchText(cardSearchText(html)));
    final parts = splitCardBack(hit.card.back);
    final html = parts == null
        ? hit.card.back
        : found(parts.answer) >= found(parts.anchor)
        ? parts.answer
        : parts.anchor;
    return html.replaceAllMapped(_bold, (match) => match[1] ?? '');
  }
}

/// Tags, formulas, blanks and entities are not words.
final _notWords = RegExp(
  r'<[^>]*>|\\\(.+?\\\)|\\\[.+?\\\]|\$\$.+?\$\$|\{\{c\d+::|\}\}|&#?\w+;',
  dotAll: true,
);

/// [html] with what he typed set in bold, for showing only: the whole
/// [query] where it stands like that, or else each of its words. It finds the
/// letters the search does, so "schrodinger" marks "Schrödinger".
String markWord(String html, String query) {
  final words = SearchWords(query);
  if (words.isEmpty) return html;
  String mark(List<String> wanted) => html.splitMapJoin(
    _notWords,
    onMatch: (token) => token[0]!,
    onNonMatch: (text) => _mark(text, wanted),
  );
  final whole = mark([words.phrase]);
  if (whole != html || words.words.length == 1) return whole;
  // A lone letter would light up in the middle of every other word.
  return mark([
    for (final word in words.words)
      if (word.length > 1) word,
  ]);
}

String _mark(String text, List<String> wanted) {
  if (wanted.isEmpty || text.trim().isEmpty) return text;
  // Every folded letter and the place in [text] it comes from.
  final folded = StringBuffer();
  final from = <int>[];
  var at = 0;
  var spaced = false;
  for (final rune in text.runes) {
    final letter = String.fromCharCode(rune);
    // Folding takes several spaces for one, and so does what he typed.
    final space = letter.trim().isEmpty;
    final plain = !space
        ? (rune < 128 ? letter.toLowerCase() : foldCardSearchText(letter))
        : spaced
        ? ''
        : ' ';
    spaced = space;
    folded.write(plain);
    from.addAll(List.filled(plain.length, at));
    at += letter.length;
  }
  from.add(at);
  final line = folded.toString();
  final bold = List.filled(text.length, false);
  for (final word in wanted) {
    for (
      var start = line.indexOf(word);
      start >= 0;
      start = line.indexOf(word, start + word.length)
    ) {
      // Up to the next letter, so an accent written apart stays with its own.
      bold.fillRange(from[start], from[start + word.length], true);
    }
  }
  final out = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    if (bold[i] && (i == 0 || !bold[i - 1])) out.write('<b>');
    out.write(text[i]);
    if (bold[i] && (i + 1 == text.length || !bold[i + 1])) out.write('</b>');
  }
  return out.toString();
}
