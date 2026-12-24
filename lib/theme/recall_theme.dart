import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../core/widgets/book/paper_route.dart';
import 'recall_palette.dart';
import 'recall_type.dart';

const _object = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(HsRadius.object)),
);

/// The family's theme, with the few parts only Recall uses.
ThemeData buildRecallTheme(RecallPalette p) {
  final base = buildHouseTheme();
  return base.copyWith(
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: PaperPageTransitionsBuilder(),
        TargetPlatform.linux: PaperPageTransitionsBuilder(),
        TargetPlatform.macOS: PaperPageTransitionsBuilder(),
        TargetPlatform.windows: PaperPageTransitionsBuilder(),
      },
    ),
    highlightColor: p.ink.withValues(alpha: .06),
    hoverColor: p.ink.withValues(alpha: .04),
    focusColor: p.ink.withValues(alpha: .08),
    // It starts and ends where the text does.
    sliderTheme: base.sliderTheme.copyWith(
      overlayColor: p.accent.withValues(alpha: .16),
      activeTickMarkColor: Colors.transparent,
      inactiveTickMarkColor: Colors.transparent,
      padding: const EdgeInsets.symmetric(vertical: 14),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(p.soft.withValues(alpha: .5)),
    ),
    snackBarTheme: base.snackBarTheme.copyWith(
      contentTextStyle: RecallType.say(p.ink),
      // Above the main button, wherever there is one.
      insetPadding: const EdgeInsets.fromLTRB(
        HsMainButton.side,
        0,
        HsMainButton.side,
        HsMainButton.fromBottom + HsMainButton.height + HsSpace.grid,
      ),
      shape: _object,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.ink,
      selectionColor: p.accent.withValues(alpha: .35),
      selectionHandleColor: p.accent,
    ),
    extensions: [p],
  );
}

/// The kit's scrolling with a hairline for a scroll bar.
class RecallScroll extends AppScrollBehavior {
  const RecallScroll();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => Scrollbar(
    controller: details.controller,
    thickness: 3,
    radius: const Radius.circular(2),
    child: child,
  );
}
