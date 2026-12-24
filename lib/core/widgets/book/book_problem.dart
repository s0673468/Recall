import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import 'book_link.dart';

/// A page that couldn't be fetched says so once, in the same words everywhere,
/// and what he can do about it. Without a connection that is why, and it's no
/// fault of anyone's.
class BookProblem extends StatelessWidget {
  const BookProblem({
    super.key,
    required this.text,
    required this.offline,
    required this.onRetry,
    this.retryKey,
  });

  final String text;
  final bool offline;
  final VoidCallback onRetry;
  final Key? retryKey;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        liveRegion: true,
        child: Text(text, style: RecallType.lead(context.palette.ink)),
      ),
      if (offline)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'You’re offline. Your cards still work.',
            style: RecallType.say(context.palette.soft),
          ),
        ),
      const SizedBox(height: 8),
      BookLink(key: retryKey, label: 'Try again', onTap: onRetry),
    ],
  );
}
