import 'package:flutter/material.dart';

/// A dark page, ink and one accent. The accent is the thing to tap; everything
/// else is ink on the page. Recall has no light look.
@immutable
class RecallPalette extends ThemeExtension<RecallPalette> {
  const RecallPalette({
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
  });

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

  /// The last page of a session: the same dark page with letters in the
  /// accent, because the last thing before sleep should not be bright.
  final Color endpaper;
  final Color endpaperKey;
  final Color onEndpaper;
  final Color onEndpaperSoft;
  final Color warning;

  static const night = RecallPalette(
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
  );

  static RecallPalette of(BuildContext context) =>
      Theme.of(context).extension<RecallPalette>() ?? night;

  @override
  RecallPalette copyWith() => this;

  @override
  RecallPalette lerp(RecallPalette? other, double t) =>
      other == null || t < .5 ? this : other;
}

extension RecallPaletteContext on BuildContext {
  RecallPalette get palette => RecallPalette.of(this);
}
