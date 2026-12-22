import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';

/// Words to tap inside a page, in sand.
class BookLink extends StatelessWidget {
  const BookLink({
    super.key,
    required this.label,
    required this.onTap,
    this.quiet = false,
  });

  final String label;
  final VoidCallback? onTap;

  /// For something he may do but nobody is asking for.
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              label,
              style: RecallType.word(quiet ? palette.soft : palette.accent),
            ),
          ),
        ),
      ),
    );
  }
}
