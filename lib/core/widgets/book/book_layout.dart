import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How the book lies open: one page on a phone or cover screen, two facing
/// pages once there is room for both to be as wide as a phone.
abstract final class BookLayout {
  static const spreadFrom = 680.0;
  static const maxSpread = 1240.0;
  static const headHeight = 56.0;
  static const keyHeight = 84.0;

  static bool isSpread(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return width >= spreadFrom && width / scale >= 560;
  }

  /// Outer margin of the page. Text and the running head share this edge, and
  /// both stay clear of a camera at the side when the phone lies down.
  static double margin(BuildContext context) {
    final sides = MediaQuery.viewPaddingOf(context);
    return _margin(context) + math.max(sides.left, sides.right);
  }

  static double _margin(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= maxSpread) return (width - maxSpread) / 2 + 48;
    if (width >= spreadFrom) return 40;
    return width < 350 ? 20 : 28;
  }

  /// Space between the text and the fold on a spread.
  static double gutter(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 1000 ? 56 : 32;

  /// Where the first line of a page sits below the running head, like the
  /// drop at the start of a chapter. Short windows and large type give it up.
  static double sink(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    if (MediaQuery.textScalerOf(context).scale(16) > 21) return 20;
    return ((height - 420) * .16).clamp(8.0, 84.0);
  }
}
