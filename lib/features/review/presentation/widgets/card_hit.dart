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

  static final _bold = RegExp(r'</?(?:b|strong)\b[^>]*>', caseSensitive: false);

  /// The answer or the line below it, whichever has the word. Only the word
  /// itself is bold here.
  String _part() {
    final parts = splitCardBack(hit.card.back);
    final html = parts == null
        ? hit.card.back
        : _has(parts.answer) || !_has(parts.anchor)
        ? parts.answer
        : parts.anchor;
    return html.replaceAll(_bold, '');
  }

  bool _has(String html) => markWord(html, query) != html;
}

/// Tags, formulas, blanks and entities are not words.
final _notWords = RegExp(
  r'<[^>]*>|\\\(.+?\\\)|\\\[.+?\\\]|\$\$.+?\$\$|\{\{c\d+::|\}\}|&#?\w+;',
  dotAll: true,
);

/// [html] with every [word] in it set in bold, for showing only.
String markWord(String html, String word) {
  final wanted = word.trim();
  if (wanted.isEmpty) return html;
  final match = RegExp(RegExp.escape(wanted), caseSensitive: false);
  return html.splitMapJoin(
    _notWords,
    onMatch: (token) => token[0]!,
    onNonMatch: (text) =>
        text.replaceAllMapped(match, (found) => '<b>${found[0]}</b>'),
  );
}
