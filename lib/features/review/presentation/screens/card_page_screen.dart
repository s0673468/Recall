import 'package:flutter/material.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../theme/recall_palette.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/recall_api.dart';
import '../widgets/card_text.dart';
import '../widgets/study_reading_action.dart';

/// One card, open to look at. Reading it here never counts as a review.
class CardPageScreen extends StatelessWidget {
  const CardPageScreen({
    super.key,
    required this.card,
    this.deck = '',
    this.api,
    this.store,
  });

  final ReviewCard card;

  /// Where it's from, when that is known.
  final String deck;

  /// For the way on to the page that explains it.
  final RecallApi? api;
  final LocalReviewStore? store;

  @override
  Widget build(BuildContext context) => BookLeaf(
    title: deck.isEmpty ? 'Card' : deck,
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
                CardAnswer(
                  card: card,
                  readingAction: api == null
                      ? null
                      : StudyReadingAction(
                          api: api!,
                          store: store,
                          tags: card.tags,
                          nativeIos: recallRunsAsNativeIos(),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
