import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

/// The family's night shore: dark quiet ground, sand for what you touch, sea
/// light for what is measured. Recall has no light look.
@immutable
class RecallPalette extends ThemeExtension<RecallPalette> {
  const RecallPalette({
    required this.page,
    required this.lift,
    required this.liftDown,
    required this.rule,
    required this.ink,
    required this.soft,
    required this.quiet,
    required this.accent,
    required this.accentDown,
    required this.onAccent,
    required this.wash,
    required this.washLine,
    required this.sea,
    required this.now,
    required this.care,
  });

  /// The ground of every page, the bar and the launch screen.
  final Color page;

  /// Objects and sheets, and what they turn when pressed.
  final Color lift;
  final Color liftDown;
  final Color rule;

  final Color ink;

  /// A second line. At least 4.5:1 on [page] and [lift].
  final Color soft;

  /// Labels and units; nothing important.
  final Color quiet;

  /// Sand: the thing to tap, the dot, the current place. Never in a chart.
  final Color accent;
  final Color accentDown;
  final Color onAccent;

  /// What a chosen word stands on, and the line inside it.
  final Color wash;
  final Color washLine;

  /// Sea: what is measured. Never on a button. [now] is its newest point.
  final Color sea;
  final Color now;

  /// Something needs him.
  final Color care;

  static const night = RecallPalette(
    page: HsColors.ground,
    lift: HsColors.lift,
    liftDown: HsColors.lift2,
    rule: HsColors.line,
    ink: HsColors.text,
    soft: HsColors.soft,
    quiet: HsColors.quiet,
    accent: HsColors.sand,
    accentDown: Color(0xFFC7B27C),
    onAccent: HsColors.onSand,
    wash: HsColors.sandWash,
    washLine: HsColors.sandLine,
    sea: HsColors.sea,
    now: HsColors.seaLight,
    care: HsColors.care,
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
