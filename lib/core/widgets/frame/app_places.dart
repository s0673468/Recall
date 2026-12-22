import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_motion.dart';
import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import '../book/book_layout.dart';

/// Where the app can go, as plain words: along the bottom of a phone, down the
/// left side of an unfolded one or a laptop. A piece of the hairline beside
/// them turns sand at the current word.
class AppPlaces extends StatelessWidget {
  const AppPlaces({
    super.key,
    required this.labels,
    required this.index,
    required this.onSelect,
    this.side = false,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelect;

  /// Runs down the left side instead of along the bottom.
  final bool side;

  static const margin = 22.0;
  static const _row = 56.0;
  static const _mark = 28.0;

  /// The bar with the gesture area under it. Never less than the 84 that puts
  /// the main button 100 above the bottom of the screen.
  static double height(BuildContext context) =>
      _row + math.max(28, MediaQuery.viewPaddingOf(context).bottom);

  static double sideWidth(BuildContext context, List<String> labels) {
    final style = RecallType.place(Colors.black);
    var widest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return margin +
        widest.ceilToDouble() +
        20 +
        MediaQuery.viewPaddingOf(context).left;
  }

  Widget _word(BuildContext context, int at) {
    final palette = context.palette;
    final current = at == index;
    return Semantics(
      button: true,
      selected: current,
      label: labels[at],
      onTap: () => onSelect(at),
      excludeSemantics: true,
      child: InkWell(
        onTap: () => onSelect(at),
        child: Align(
          alignment: side ? AlignmentDirectional.centerStart : Alignment.center,
          child: Padding(
            padding: EdgeInsets.only(
              left: side ? margin + MediaQuery.viewPaddingOf(context).left : 0,
            ),
            child: Text(
              labels[at],
              maxLines: 1,
              softWrap: false,
              style: RecallType.place(current ? palette.ink : palette.quiet),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final slide = HouseMotion.duration(context, RecallMotion.change);
    final words = [
      for (var at = 0; at < labels.length; at++) _word(context, at),
    ];
    if (side) {
      return SizedBox(
        width: sideWidth(context, labels),
        child: Stack(
          children: [
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: 1,
              child: ColoredBox(color: palette.rule),
            ),
            AnimatedPositioned(
              duration: slide,
              curve: RecallMotion.curve,
              right: 0,
              width: 2,
              top: index * _row + (_row - _mark) / 2,
              height: _mark,
              child: ColoredBox(color: palette.accent),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final word in words) SizedBox(height: _row, child: word),
              ],
            ),
          ],
        ),
      );
    }
    return ColoredBox(
      color: palette.page,
      child: SizedBox(
        height: height(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: margin),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final cell = constraints.maxWidth / labels.length;
              return Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 1,
                    child: ColoredBox(color: palette.rule),
                  ),
                  AnimatedPositioned(
                    duration: slide,
                    curve: RecallMotion.curve,
                    top: 0,
                    height: 2,
                    left: cell * index + (cell - _mark) / 2,
                    width: _mark,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: palette.accent,
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(2),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: _row,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final word in words) Expanded(child: word),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The page with its words around it: along the bottom of one page, down the
/// side of two. [child] measures itself by the room that is left.
class AppFrame extends StatelessWidget {
  const AppFrame({
    super.key,
    required this.labels,
    required this.index,
    required this.onSelect,
    required this.child,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final side = BookLayout.fitsSpread(context);
    final words = AppPlaces(
      labels: labels,
      index: index,
      onSelect: onSelect,
      side: side,
    );
    return AppPlace(
      index: index,
      child: BookArea(
        spread: side,
        rail: side ? AppPlaces.sideWidth(context, labels) : 0,
        child: Stack(
          children: [
            Positioned.fill(
              bottom: side ? 0 : AppPlaces.height(context),
              // The bar already stands on the gesture area.
              child: MediaQuery.removeViewPadding(
                context: context,
                removeBottom: !side,
                child: child,
              ),
            ),
            if (side)
              Positioned(
                top:
                    MediaQuery.viewPaddingOf(context).top +
                    BookLayout.headHeight,
                bottom: 0,
                left: 0,
                child: words,
              )
            else
              Positioned(left: 0, right: 0, bottom: 0, child: words),
          ],
        ),
      ),
    );
  }
}

/// Which place is on screen, for the pages kept alive behind the others.
class AppPlace extends InheritedWidget {
  const AppPlace({super.key, required this.index, required super.child});

  final int index;

  static int? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPlace>()?.index;

  @override
  bool updateShouldNotify(AppPlace old) => index != old.index;
}
