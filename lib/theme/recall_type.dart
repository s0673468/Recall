import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter/widgets.dart';
import 'package:house_style/house_style.dart';

import 'recall_palette.dart';

/// Two voices. Cards and explainers are set in STIX Two, the face drawn for
/// scientific books, so prose and formulas share one page. Everything to tap,
/// scan or measure is in the family's DM Sans.
abstract final class RecallType {
  static const book = 'packages/house_style/${HsType.readingFamily}';
  static const mono = 'IBM Plex Mono';

  /// TeX's italics look slightly small beside the book face.
  static const mathScale = 1.06;

  static TextStyle _book(
    double size,
    double line,
    Color color, [
    FontWeight weight = FontWeight.w400,
  ]) => TextStyle(
    // The kit's own styles name a font inside its package, and a style that
    // inherits from one would look for this face there and miss it.
    inherit: false,
    textBaseline: TextBaseline.alphabetic,
    fontFamily: book,
    fontSize: size,
    height: line / size,
    fontWeight: weight,
    color: color,
    leadingDistribution: TextLeadingDistribution.even,
  );

  /// A question fills the page: the shorter it is, the larger it is set. A
  /// laptop page has room for one size more; [large] text on a phone needs one
  /// less, because the reader has already made it bigger.
  static TextStyle question(
    RecallPalette p,
    int letters, {
    bool large = false,
    bool wide = false,
  }) => large || letters > 190
      ? _book(22, 32, p.ink)
      : letters > 100
      ? (wide ? _book(28, 39, p.ink) : _book(25, 35, p.ink))
      : wide
      ? (letters > 48 ? _book(34, 45, p.ink) : _book(42, 52, p.ink))
      : letters > 48
      ? _book(28, 38, p.ink)
      : _book(34, 43, p.ink);

  static TextStyle answer(
    RecallPalette p,
    int letters, {
    bool large = false,
    bool wide = false,
  }) => large || letters > 110
      ? _book(21, 31, p.ink, FontWeight.w600)
      : wide
      ? _book(27, 37, p.ink, FontWeight.w600)
      : _book(24, 33, p.ink, FontWeight.w600);

  /// An answer that is only a formula, in the formula's own weight.
  static TextStyle formula(RecallPalette p) => _book(31, 44, p.ink);

  /// The line that makes the answer click.
  static TextStyle note(RecallPalette p, {bool wide = false}) =>
      wide ? _book(22, 33, p.soft) : _book(20, 30, p.soft);

  /// Answers in older shapes: lists, paragraphs.
  static TextStyle plainAnswer(RecallPalette p) => _book(21, 32, p.ink);

  static TextStyle body(RecallPalette p) => _book(20, 31, p.ink);
  static TextStyle lede(RecallPalette p) => _book(24, 34, p.ink);
  static TextStyle title(RecallPalette p) => _book(34, 40, p.ink);

  /// The title of an explainer in a list of them.
  static TextStyle entry(Color color) => _book(20, 28, color);

  /// A line of an answer under the question it belongs to.
  static TextStyle excerpt(Color color) => _book(17, 25, color);
  static TextStyle heading(RecallPalette p) =>
      _book(24, 31, p.ink, FontWeight.w600);

  /// The word on a key.
  static TextStyle key(Color color, {bool strong = false}) =>
      (strong ? HsMainButton.labelStyle : HsSplit.labelStyle).copyWith(
        color: color,
      );

  /// The one thing a page has to say, large and thin like the big number.
  static final statement = HsType.display.copyWith(
    fontSize: 44,
    height: 48 / 44,
    letterSpacing: 44 * -.02,
  );

  /// The line a page leads with, and what he types.
  static TextStyle lead(Color color) => HsType.lead.copyWith(color: color);

  /// One line in a list, and running text outside the book.
  static TextStyle say(Color color) => HsType.body.copyWith(color: color);

  /// A second, softer line.
  static TextStyle second(Color color) =>
      HsType.supporting.copyWith(color: color);

  /// A word to tap.
  static TextStyle word(Color color) => HsType.label.copyWith(color: color);
}

/// Gets the book face from the kit and the code face from `assets/fonts/`. A
/// slow load is capped so it can never hold back the first card.
Future<void> loadRecallFonts() async {
  try {
    await Future.wait([
      loadHouseReadingFont(),
      (FontLoader(RecallType.mono)
            ..addFont(rootBundle.load('assets/fonts/IBMPlexMono-Regular.ttf')))
          .load(),
    ]).timeout(const Duration(seconds: 2));
  } catch (_) {}
}
