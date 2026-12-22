import 'package:flutter/material.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../theme/recall_palette.dart';
import '../../data/models.dart';
import '../widgets/card_text.dart';

/// One card, open to look at. Reading it here never counts as a review.
class CardPageScreen extends StatelessWidget {
  const CardPageScreen({super.key, required this.card});

  final ReviewCard card;

  @override
  Widget build(BuildContext context) => BookLeaf(
    title: 'Card',
    child: LayoutBuilder(
      builder: (context, _) => BookSpread(
        left: CardQuestion(card: card, revealed: true),
        right: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!BookLayout.isSpread(context))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 27),
                    child: ColoredBox(
                      color: context.palette.rule,
                      child: const SizedBox(height: 1),
                    ),
                  ),
                CardAnswer(card: card),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
