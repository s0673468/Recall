import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_type.dart';
import '../book/book_layout.dart';

/// Where the one main button sits: always the same height above the bottom of
/// the glass, so the thumb finds it without looking.
abstract final class MainAction {
  static const height = HsMainButton.height;
  static const radius = Radius.circular(HsMainButton.radius);

  /// Its edges are the edges of the text above it.
  static EdgeInsets around(
    BuildContext context, {
    required bool bar,
    required bool facing,
  }) {
    final margin = BookLayout.margin(context);
    return EdgeInsets.fromLTRB(
      facing ? BookLayout.gutter(context) : margin,
      HsMainButton.gap,
      margin,
      below(context, bar: bar),
    );
  }

  /// Space under the button. [bar] is true where the bar of words already
  /// takes most of it. A low window or an open keyboard gives it up.
  static double below(BuildContext context, {required bool bar}) {
    const gap = HsMainButton.gap;
    if (bar || MediaQuery.viewInsetsOf(context).bottom > 0) return gap;
    final inset = MediaQuery.viewPaddingOf(context).bottom;
    return BookLayout.isLow(context)
        ? math.max(gap, inset)
        : math.max(HsMainButton.fromBottom, inset + gap);
  }
}

/// The family's main button in its fixed place.
class MainButton extends StatelessWidget {
  const MainButton({
    super.key,
    this.buttonKey,
    required this.label,
    required this.onPressed,
    this.bar = false,
    this.facing = false,
  });

  /// On the button itself, without the space around it.
  final Key? buttonKey;
  final String label;
  final VoidCallback? onPressed;

  /// Whether the bar of words lies under it.
  final bool bar;

  /// Whether it belongs to the right page of two.
  final bool facing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: MainAction.around(context, bar: bar, facing: facing),
    child: HouseMainButton(key: buttonKey, label: label, onPressed: onPressed),
  );
}

/// A key: one word on a rounded ground.
class PadKey extends StatelessWidget {
  const PadKey({
    super.key,
    required this.label,
    required this.color,
    required this.pressed,
    required this.onColor,
    required this.onPressed,
    this.strong = false,
    this.child,
  });

  final String label;
  final Color color;
  final Color pressed;
  final Color onColor;
  final VoidCallback? onPressed;
  final bool strong;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Semantics(
    // Its own place on the page, or a screen reader takes the page for it.
    container: true,
    button: true,
    enabled: onPressed != null,
    label: label,
    onTap: onPressed,
    excludeSemantics: true,
    child: Material(
      color: color,
      borderRadius: const BorderRadius.all(MainAction.radius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        highlightColor: pressed,
        child: Center(
          heightFactor: 1,
          child:
              child ??
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: RecallType.key(onColor, strong: strong),
                ),
              ),
        ),
      ),
    ),
  );
}
