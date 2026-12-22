import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:house_style/house_style.dart';

/// How the book lies open: one page on a phone or cover screen, two facing
/// pages once there is room for both to be as wide as a phone.
abstract final class BookLayout {
  static const spreadFrom = 680.0;
  static const maxSpread = 1240.0;

  static bool isSpread(BuildContext context) {
    final area = BookArea.maybeOf(context);
    if (area != null) return area.spread;
    return fitsSpread(context);
  }

  /// Whether the whole window has room for two pages.
  static bool fitsSpread(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return width >= spreadFrom && width / scale >= 560;
  }

  /// Outer margin of the page. It stays clear of a camera at the side when
  /// the phone lies down.
  static double margin(BuildContext context) {
    final sides = MediaQuery.viewPaddingOf(context);
    return _margin(context) + math.max(sides.left, sides.right);
  }

  static double _margin(BuildContext context) {
    if (!isSpread(context)) return HsLayout.pageMargin;
    final width = MediaQuery.sizeOf(context).width;
    return math.max(HsLayout.pageMargin, (width - maxSpread) / 2);
  }

  /// Space above the name or a page's title. A low window has none to spare.
  static double aboveHead(BuildContext context) =>
      isLow(context) ? HsSpace.grid : houseTopSpace(context);

  static bool isLow(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 500;

  /// Space between the text and the fold on a spread.
  static double gutter(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 1000 ? 56 : HsLayout.pageMargin;

  /// Where the first line of a page sits below the head, like the drop at the
  /// start of a chapter. Short windows and large type give it up.
  static double sink(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    if (MediaQuery.textScalerOf(context).scale(16) > 21) return 16;
    return ((height - 420) * .12).clamp(8.0, 48.0);
  }
}

/// Whether the places stand beside the page, which measures itself by the room
/// that is left.
class BookArea extends InheritedWidget {
  const BookArea({super.key, required this.spread, required super.child});

  final bool spread;

  static BookArea? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BookArea>();

  @override
  bool updateShouldNotify(BookArea old) => spread != old.spread;
}
