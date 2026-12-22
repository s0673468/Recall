import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How the book lies open: one page on a phone or cover screen, two facing
/// pages once there is room for both to be as wide as a phone.
abstract final class BookLayout {
  static const spreadFrom = 680.0;
  static const maxSpread = 1240.0;
  static const headHeight = 56.0;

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
    if (!isSpread(context)) return 22;
    final width = MediaQuery.sizeOf(context).width;
    return math.max(22, (width - maxSpread) / 2);
  }

  /// Space between the text and the fold on a spread.
  static double gutter(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 1000 ? 56 : 22;

  /// Where the first line of a page sits below the head, like the drop at the
  /// start of a chapter. Short windows and large type give it up.
  static double sink(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    if (MediaQuery.textScalerOf(context).scale(16) > 21) return 16;
    return ((height - 420) * .12).clamp(8.0, 48.0);
  }
}

/// How the window is shared out between the words that lead between places and
/// the page beside or above them.
class BookArea extends InheritedWidget {
  const BookArea({
    super.key,
    required this.spread,
    this.rail = 0,
    required super.child,
  });

  final bool spread;

  /// Width of the words down the left side; none where they run along the
  /// bottom.
  final double rail;

  static BookArea? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BookArea>();

  @override
  bool updateShouldNotify(BookArea old) =>
      spread != old.spread || rail != old.rail;
}

/// Everything under the head. Where the places run down the left side it
/// starts beside them and measures itself by the room that is left.
class BookBody extends StatelessWidget {
  const BookBody({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final rail = BookArea.maybeOf(context)?.rail ?? 0;
    if (rail == 0) return child;
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(left: rail),
      child: MediaQuery(
        data: media
            .removeViewPadding(removeLeft: true)
            .copyWith(size: Size(media.size.width - rail, media.size.height)),
        child: child,
      ),
    );
  }
}
