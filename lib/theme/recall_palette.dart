import 'package:flutter/material.dart';

/// Paper, ink and one yellow. Yellow is the thing to tap; everything else is
/// ink on the page. Day and night are designed separately, not inverted.
@immutable
class RecallPalette extends ThemeExtension<RecallPalette> {
  const RecallPalette({
    required this.brightness,
    required this.page,
    required this.ink,
    required this.soft,
    required this.faint,
    required this.rule,
    required this.key,
    required this.keyDown,
    required this.accent,
    required this.accentDown,
    required this.onAccent,
    required this.endpaper,
    required this.endpaperKey,
    required this.onEndpaper,
    required this.onEndpaperSoft,
    required this.warning,
    required this.figure,
  });

  final Brightness brightness;

  /// The page itself, edge to edge.
  final Color page;
  final Color ink;

  /// Supporting text. At least 4.5:1 on [page] and [key].
  final Color soft;

  /// Disabled marks and page edges, never text that must be read.
  final Color faint;
  final Color rule;

  /// Resting and pressed keys of the pad at the foot of the page.
  final Color key;
  final Color keyDown;
  final Color accent;
  final Color accentDown;
  final Color onAccent;

  /// The sheet at the back of the book, where a session ends. By day it is
  /// yellow with ink on it. By night it is the same dark page with yellow
  /// letters, because the last thing before sleep should not be bright.
  final Color endpaper;
  final Color endpaperKey;
  final Color onEndpaper;
  final Color onEndpaperSoft;
  final Color warning;

  /// Explainer figures are drawn in five fixed colours meant for a dark page.
  /// They keep their hue, so words like "the green line" stay true, and only
  /// change in strength to stay readable on this page. Empty means as drawn.
  final Map<Color, Color> figure;

  static final day = RecallPalette(
    brightness: Brightness.light,
    page: const Color(0xFFFCFCFA),
    ink: const Color(0xFF17181A),
    soft: const Color(0xFF57585C),
    faint: const Color(0xFFB4B5B1),
    rule: const Color(0xFFDBDBD6),
    key: const Color(0xFFF0F0EC),
    keyDown: const Color(0xFFE2E2DC),
    accent: const Color(0xFFFFD62E),
    accentDown: const Color(0xFFF2C60F),
    onAccent: const Color(0xFF17181A),
    endpaper: const Color(0xFFFFD62E),
    endpaperKey: const Color(0xFFF5C916),
    onEndpaper: const Color(0xFF17181A),
    onEndpaperSoft: const Color(0xFF4F4410),
    warning: const Color(0xFFA8371F),
    figure: {
      const Color(0xFFD6D2DC): const Color(0xFF17181A),
      const Color(0xFF8A8595): const Color(0xFF76777C),
      const Color(0xFFA78BFA): const Color(0xFF6A4BE0),
      const Color(0xFF6EE7B7): const Color(0xFF0B8A60),
      const Color(0xFFFBBF24): const Color(0xFFC27C00),
    },
  );

  static const night = RecallPalette(
    brightness: Brightness.dark,
    page: Color(0xFF131416),
    ink: Color(0xFFECEAE4),
    soft: Color(0xFFA9A7A1),
    faint: Color(0xFF55565B),
    rule: Color(0xFF313237),
    key: Color(0xFF1E1F23),
    keyDown: Color(0xFF2A2B30),
    accent: Color(0xFFCBA63C),
    accentDown: Color(0xFFB8952F),
    onAccent: Color(0xFF131416),
    endpaper: Color(0xFF131416),
    endpaperKey: Color(0xFF1E1F23),
    onEndpaper: Color(0xFFE6C04A),
    onEndpaperSoft: Color(0xFFA9A7A1),
    warning: Color(0xFFE59A80),
    figure: {},
  );

  static RecallPalette of(BuildContext context) =>
      Theme.of(context).extension<RecallPalette>() ?? night;

  @override
  RecallPalette copyWith() => this;

  // The page changes colour in one step. A half-way grey is never a page.
  @override
  RecallPalette lerp(RecallPalette? other, double t) =>
      other == null || t < .5 ? this : other;
}

extension RecallPaletteContext on BuildContext {
  RecallPalette get palette => RecallPalette.of(this);
}
