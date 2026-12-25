import 'dart:ui';

import 'package:flutter/painting.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Prints an explainer's drawing in the page's own light: softer colours on
/// the dark page and greys without a tint. Every colour stays the colour it is
/// called in the text, and the drawing itself is never touched.
class FigureInk extends ColorMapper {
  const FigureInk();

  @override
  Color substitute(String? id, String element, String attribute, Color color) =>
      soften(color);

  static Color soften(Color color) {
    final hsl = HSLColor.fromColor(color);
    final vivid = clampDouble(color.maxChannel - color.minChannel, 0, 1);
    if (vivid < .1) {
      // Words and axes, in the cool grey of the rest of the page.
      return HSLColor.fromAHSL(
        hsl.alpha,
        200,
        vivid == 0 ? 0 : .05,
        hsl.lightness,
      ).toColor();
    }
    return hsl
        .withSaturation(hsl.saturation * .58)
        // What was only bright because it glowed still stands out.
        .withLightness(
          hsl.lightness > .5
              ? clampDouble(hsl.lightness, .64, .82)
              : hsl.lightness,
        )
        .toColor();
  }
}

extension on Color {
  double get maxChannel => [r, g, b].reduce((a, b) => a > b ? a : b);
  double get minChannel => [r, g, b].reduce((a, b) => a < b ? a : b);
}
