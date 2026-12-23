import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import 'recall_palette.dart';
import 'recall_type.dart';

const _object = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(HsRadius.object)),
);

/// The family's theme, with the few parts only Recall uses.
ThemeData buildRecallTheme(RecallPalette p) {
  final base = buildHouseTheme();
  return base.copyWith(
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
    timePickerTheme: TimePickerThemeData(
      // Without its own size the clock takes the family's largest type, which
      // is for one number on a page and is cut off in here.
      hourMinuteTextStyle: HsType.display,
      // Whole at the largest text size too.
      dayPeriodTextStyle: HsType.label,
      dayPeriodColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? p.liftDown
            : Colors.transparent,
      ),
      dayPeriodTextColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected) ? p.accent : p.soft,
      ),
      dayPeriodBorderSide: BorderSide(color: p.liftDown),
      backgroundColor: p.lift,
      dialBackgroundColor: p.liftDown,
      dialHandColor: p.accent,
      dialTextColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected) ? p.onAccent : p.ink,
      ),
      hourMinuteColor: WidgetStateColor.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? p.accent : p.liftDown,
      ),
      hourMinuteTextColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected) ? p.onAccent : p.ink,
      ),
      shape: _object,
      hourMinuteShape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(HsRadius.word)),
      ),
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
