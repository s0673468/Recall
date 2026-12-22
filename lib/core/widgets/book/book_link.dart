import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';

/// Words to tap inside a page: ink on a yellow line.
class BookLink extends StatelessWidget {
  const BookLink({
    super.key,
    required this.label,
    required this.onTap,
    this.color,
    this.line,
  });

  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final Color? line;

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
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: line ?? palette.accent, width: 2),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 1),
                child: Text(
                  label,
                  style: RecallType.ui(color ?? palette.ink, size: 17),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
