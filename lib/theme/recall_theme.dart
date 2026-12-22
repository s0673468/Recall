import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import 'recall_palette.dart';
import 'recall_type.dart';

/// The kit's theme with Recall's paper and ink laid over it.
ThemeData buildRecallTheme(RecallPalette p) {
  final base = buildHouseTheme(accent: p.accent);
  final scheme = ColorScheme(
    brightness: p.brightness,
    primary: p.accent,
    onPrimary: p.onAccent,
    primaryContainer: p.key,
    onPrimaryContainer: p.ink,
    secondary: p.soft,
    onSecondary: p.page,
    surface: p.page,
    onSurface: p.ink,
    onSurfaceVariant: p.soft,
    surfaceContainerLowest: p.page,
    surfaceContainerLow: p.page,
    surfaceContainer: p.key,
    surfaceContainerHigh: p.key,
    surfaceContainerHighest: p.keyDown,
    surfaceTint: Colors.transparent,
    shadow: Colors.transparent,
    scrim: Colors.black,
    outline: p.soft,
    outlineVariant: p.rule,
    error: p.warning,
    onError: p.page,
  );
  return base.copyWith(
    brightness: p.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.page,
    canvasColor: p.page,
    dividerColor: p.rule,
    disabledColor: p.faint,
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
        shape: const RoundedRectangleBorder(),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.page,
      modalBackgroundColor: p.page,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalBarrierColor: Colors.black.withValues(alpha: .5),
      shape: const RoundedRectangleBorder(),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.ink,
      selectionColor: p.accent.withValues(alpha: .35),
      selectionHandleColor: p.accent,
    ),
    extensions: [p],
  );
}

/// Bar icons that read on [surface], edge to edge.
SystemUiOverlayStyle recallSystemBars(Color surface) {
  final light = surface.computeLuminance() > .4;
  final icons = light ? Brightness.dark : Brightness.light;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: icons,
    statusBarBrightness: light ? Brightness.light : Brightness.dark,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: icons,
    systemStatusBarContrastEnforced: false,
    systemNavigationBarContrastEnforced: false,
  );
}
