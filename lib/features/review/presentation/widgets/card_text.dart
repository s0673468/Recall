import 'package:flutter/material.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../data/models.dart';
import '../../domain/card_back.dart';
import 'card_face.dart';

final _markup = RegExp(r'<[^>]+>|\{\{c\d+::|\}\}');
final _maths = RegExp(r'\\\(.+?\\\)|\\\[.+?\\\]|\$\$.+?\$\$', dotAll: true);

/// Roughly how many letters [html] takes on the page.
int _letters(String html) =>
    html.replaceAll(_maths, 'xxxxxxxx').replaceAll(_markup, '').trim().length;

bool _large(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(16) > 21;

bool _wide(BuildContext context) => MediaQuery.sizeOf(context).width >= 1100;

/// A card's question, set as the opening of a page: larger when it is short.
class CardQuestion extends StatelessWidget {
  const CardQuestion({super.key, required this.card, this.revealed = false});

  final ReviewCard card;
  final bool revealed;

  @override
  Widget build(BuildContext context) => CardFace(
    html: card.front,
    previousCardFields: const [],
    textAlign: TextAlign.start,
    hasLatex: card.hasLatex,
    latexSvg: card.latexSvg,
    cacheKey: '${card.id}:front',
    style: BookLayout.reading(
      context,
      RecallType.question(
        context.palette,
        _letters(card.front),
        large: _large(context),
        wide: _wide(context),
      ),
    ),
    selectable: false,
    balanced: true,
    // The deleted answers live in the front's {{cN::…}} markup, so the front
    // itself fills them in on flip (the back is the extra field and is often
    // just a summary). A no-op for non-cloze fronts.
    revealCloze: revealed,
  );
}

/// A card's answer: the answer itself in semi-bold, then the line that makes
/// it click.
class CardAnswer extends StatelessWidget {
  const CardAnswer({super.key, required this.card, this.readingAction});

  final ReviewCard card;
  final Widget? readingAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final parts = splitCardBack(card.back);
    Widget face(
      String html,
      String suffix,
      TextStyle style, {
      bool svg = false,
      String? priorAnswer,
      bool answer = false,
    }) => CardFace(
      balanced: answer,
      tidy: !answer,
      previousCardFields: [card.front, ?priorAnswer],
      html: html,
      hasLatex: card.hasLatex,
      latexSvg: svg ? card.latexSvg : null,
      cacheKey: '${card.id}:back$suffix',
      selectable: false,
      textAlign: TextAlign.start,
      style: BookLayout.reading(context, style),
      revealCloze: true,
    );
    return Column(
      key: ValueKey('study_answer_${card.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (parts == null)
          face(card.back, '', RecallType.plainAnswer(palette), svg: true)
        else ...[
          face(
            parts.answer,
            ':answer',
            parts.answer.replaceAll(_maths, '').trim().isEmpty
                ? RecallType.formula(palette)
                : RecallType.answer(
                    palette,
                    _letters(parts.answer),
                    large: _large(context),
                    wide: _wide(context),
                  ),
            answer: true,
          ),
          const SizedBox(height: 16),
          face(
            parts.anchor,
            ':anchor',
            RecallType.note(palette, wide: _wide(context)),
            priorAnswer: parts.answer,
          ),
        ],
        ?readingAction,
      ],
    );
  }
}
