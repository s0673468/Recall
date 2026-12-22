import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import 'book_layout.dart';

/// The single key at the foot of a page: edge to edge and down to the bottom
/// of the glass, so a thumb finds it without looking.
class FootKey extends StatelessWidget {
  const FootKey({
    super.key,
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.color,
    this.onColor,
    this.height = BookLayout.keyHeight,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final Color? color;
  final Color? onColor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return PadKey(
      label: label,
      height: height,
      color: color ?? (primary ? palette.accent : palette.key),
      pressed: primary ? palette.accentDown : palette.keyDown,
      onColor: onColor ?? (primary ? palette.onAccent : palette.ink),
      onPressed: onPressed,
    );
  }
}

class PadKey extends StatelessWidget {
  const PadKey({
    super.key,
    required this.label,
    required this.color,
    required this.pressed,
    required this.onColor,
    required this.onPressed,
    this.height = BookLayout.keyHeight,
    this.bleed = true,
    this.child,
  });

  final String label;
  final Color color;
  final Color pressed;
  final Color onColor;
  final VoidCallback? onPressed;
  final double height;

  /// Whether the key runs on under the gesture bar.
  final bool bleed;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewPaddingOf(context).bottom;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      onTap: onPressed,
      excludeSemantics: true,
      child: Material(
        color: color,
        child: InkWell(
          onTap: onPressed,
          highlightColor: pressed,
          child: Padding(
            padding: EdgeInsets.only(
              // The word sits a little low, so it looks centred on the whole key.
              top: bleed ? inset * .35 : 0,
              bottom: bleed ? inset * .65 : 0,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: height,
                minWidth: double.infinity,
              ),
              child: Center(
                heightFactor: 1,
                child:
                    child ??
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: RecallType.ui(onColor, size: 17),
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
