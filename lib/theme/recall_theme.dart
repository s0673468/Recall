import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import 'recall_palette.dart';
import 'recall_type.dart';

const _round = Radius.circular(22);
const _object = BorderRadius.all(_round);
const _soft = BorderRadius.all(Radius.circular(14));

/// The kit's theme in the family's night colours.
ThemeData buildRecallTheme(RecallPalette p) {
  final base = buildHouseTheme(accent: p.accent);
  final scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: p.accent,
    onPrimary: p.onAccent,
    primaryContainer: p.lift,
    onPrimaryContainer: p.ink,
    secondary: p.soft,
    onSecondary: p.page,
    surface: p.page,
    onSurface: p.ink,
    onSurfaceVariant: p.soft,
    surfaceContainerLowest: p.page,
    surfaceContainerLow: p.page,
    surfaceContainer: p.lift,
    surfaceContainerHigh: p.lift,
    surfaceContainerHighest: p.liftDown,
    surfaceTint: Colors.transparent,
    shadow: Colors.transparent,
    scrim: Colors.black,
    outline: p.soft,
    outlineVariant: p.rule,
    error: p.care,
    onError: p.page,
  );
  return base.copyWith(
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.page,
    canvasColor: p.page,
    dividerColor: p.rule,
    disabledColor: p.quiet,
    highlightColor: p.ink.withValues(alpha: .06),
    hoverColor: p.ink.withValues(alpha: .04),
    focusColor: p.ink.withValues(alpha: .08),
    iconTheme: IconThemeData(color: p.soft, size: 24),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: p.soft,
        minimumSize: const Size.square(48),
      ),
    ),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: p.page,
      foregroundColor: p.ink,
    ),
    textTheme: base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.ink,
        minimumSize: const Size.square(48),
        textStyle: RecallType.ui(p.ink),
        shape: const RoundedRectangleBorder(borderRadius: _soft),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.lift,
      modalBackgroundColor: p.lift,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalBarrierColor: Colors.black.withValues(alpha: .5),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: _round),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(p.soft.withValues(alpha: .5)),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 2,
      activeTrackColor: p.accent,
      inactiveTrackColor: p.rule,
      activeTickMarkColor: Colors.transparent,
      inactiveTickMarkColor: Colors.transparent,
      thumbColor: p.accent,
      overlayColor: p.accent.withValues(alpha: .16),
      padding: const EdgeInsets.symmetric(vertical: 14),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? p.onAccent : p.soft,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? p.accent : p.liftDown,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? p.accent : p.quiet,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.liftDown,
      contentTextStyle: RecallType.say(p.ink),
      actionTextColor: p.accent,
      elevation: 0,
      // Above the main button, wherever there is one.
      insetPadding: const EdgeInsets.fromLTRB(22, 0, 22, 176),
      shape: const RoundedRectangleBorder(borderRadius: _object),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.lift,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: _object),
    ),
    timePickerTheme: TimePickerThemeData(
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
      shape: const RoundedRectangleBorder(borderRadius: _object),
      hourMinuteShape: const RoundedRectangleBorder(borderRadius: _soft),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.ink,
      selectionColor: p.accent.withValues(alpha: .35),
      selectionHandleColor: p.accent,
    ),
    extensions: [p],
  );
}

/// Light icons over the dark page, edge to edge.
const recallSystemBars = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: Colors.transparent,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.light,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarContrastEnforced: false,
);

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
