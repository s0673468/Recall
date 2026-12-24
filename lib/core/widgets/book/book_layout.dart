import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:house_style/house_style.dart';

/// How the book lies open: one page on a phone, folded or unfolded, and two
/// facing pages in a laptop window.
abstract final class BookLayout {
  static const maxSpread = 1240.0;

  static bool isSpread(BuildContext context) {
    final area = BookArea.maybeOf(context);
    if (area != null) return area.spread;
    return fitsSpread(context);
  }

  /// Whether the whole window has room for two pages.
  static bool fitsSpread(BuildContext context) => HouseTwoPages.fit(context);

  /// Whether this is the phone's one page with room to spare: unfolded.
  static bool isRoomy(BuildContext context) =>
      !isSpread(context) && HouseRoom.roomy(MediaQuery.sizeOf(context));

  /// Something to read, set larger where the page has the room.
  static TextStyle reading(BuildContext context, TextStyle style) =>
      isRoomy(context)
      ? style.apply(fontSizeFactor: HsLayout.readingGrowth)
      : style;

  /// The most a picture may be tall on a wide page, so its title or its text
  /// stays in sight. A phone upright and a spread set it by their width.
  static double pictureHeight(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return isSpread(context) || size.width < HsLayout.roomFrom
        ? double.infinity
        : math.max(size.height * .5, 220);
  }

  /// Outer margin of the text: it keeps one comfortable measure in the middle
  /// of a wide page. It stays clear of a camera at the side when
  /// the phone lies down.
  static double margin(BuildContext context) {
    final sides = MediaQuery.viewPaddingOf(context);
    return _margin(context) + math.max(sides.left, sides.right);
  }

  /// Outer margin of a picture or a chart, which may be wider than the text.
  static double edge(BuildContext context) => margin(context) - inset(context);

  /// How much further in the text starts than a picture does.
  static double inset(BuildContext context) =>
      isSpread(context) ? 0 : _margin(context) - HsLayout.pageMargin;

  static double _margin(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (!isSpread(context)) return HouseRoom.margin(width);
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

/// Holds text to its measure on a page that is as wide as its pictures.
class BookMeasure extends StatelessWidget {
  const BookMeasure({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: BookLayout.inset(context)),
    child: child,
  );
}

/// Marks a part of a `BookSpread` that takes the whole width of the page.
/// What it holds to read goes in a [BookMeasure].
class BookWide extends StatelessWidget {
  const BookWide({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
