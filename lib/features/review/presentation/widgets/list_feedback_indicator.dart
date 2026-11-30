import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../domain/list_feedback.dart';

/// Passive status icons: keep the row's single navigation target and distinguish
/// the two states by shape and accessible text as well as color.
class ListFeedbackIndicator extends StatelessWidget {
  final ListFeedback feedback;

  const ListFeedbackIndicator({super.key, required this.feedback});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (feedback.liked)
        const Icon(
          Icons.thumb_up_outlined,
          size: 16,
          color: HsColors.accent,
          semanticLabel: 'Has liked cards',
        ),
      if (feedback.liked && feedback.disliked)
        const SizedBox(width: HsSpace.relatedLines),
      if (feedback.disliked)
        const Icon(
          Icons.thumb_down_outlined,
          size: 16,
          color: HsColors.textMuted,
          semanticLabel: 'Has disliked cards',
        ),
    ],
  );
}
