import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter/widgets.dart';
import 'package:house_style/house_style.dart';

import 'recall_palette.dart';

/// Two voices. Cards and explainers are set in STIX Two, the face drawn for
/// scientific books, so prose and formulas share one page. Everything to tap,
/// scan or measure is in the family's DM Sans.
abstract final class RecallType {
  static const book = 'STIX Two Text';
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
      ? _book(34, 45, p.ink)
      : _book(28, 38, p.ink);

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
  static TextStyle formula(RecallPalette p) => _book(26, 38, p.ink);

  /// The line that makes the answer click.
  static TextStyle note(RecallPalette p, {bool wide = false}) =>
      wide ? _book(22, 33, p.soft) : _book(20, 30, p.soft);

  /// Answers in older shapes: lists, paragraphs.
  static TextStyle plainAnswer(RecallPalette p) => _book(21, 32, p.ink);

  static TextStyle body(RecallPalette p) => _book(20, 31, p.ink);
  static TextStyle lede(RecallPalette p) => _book(24, 34, p.ink);
  static TextStyle title(RecallPalette p) => _book(34, 40, p.ink);
  static TextStyle heading(RecallPalette p) =>
      _book(24, 31, p.ink, FontWeight.w600);

  static TextStyle _sans(
    double size,
    double line,
    Color color, [
    FontWeight weight = FontWeight.w400,
    double tracking = 0,
  ]) => HsType.label.copyWith(
    color: color,
    fontSize: size,
    height: line / size,
    fontWeight: weight,
    letterSpacing: size * tracking,
  );

  /// The app's name, and the title of a page opened over another one.
  static TextStyle name(RecallPalette p) =>
      _sans(21, 26, p.ink, FontWeight.w600, -.01);
  static TextStyle pageTitle(RecallPalette p) =>
      _sans(18, 24, p.ink, FontWeight.w600, -.005);

  /// The words that lead between places.
  static TextStyle place(Color color) => _sans(15, 20, color, FontWeight.w500);

  /// The word on a key.
  static TextStyle key(Color color, {bool strong = false}) => strong
      ? _sans(17, 24, color, FontWeight.w600)
      : _sans(16, 24, color, FontWeight.w500);

  /// The one thing a page has to say, large and thin like the big number.
  static TextStyle statement(RecallPalette p) =>
      _sans(44, 48, p.ink, FontWeight.w300, -.035);
  static TextStyle number(RecallPalette p) =>
      _sans(96, 100, p.ink, FontWeight.w300, -.045);

  /// One line in a list, and running text outside the book.
  static TextStyle entry(Color color) => _sans(17, 24, color);
  static TextStyle say(Color color) => _sans(16, 24, color);
  static TextStyle label(RecallPalette p) =>
      _sans(14, 20, p.quiet, FontWeight.w500);

  static TextStyle ui(Color color, {double size = 16, bool strong = false}) =>
      _sans(
        size,
        size * 1.5,
        color,
        strong ? FontWeight.w600 : FontWeight.w500,
      );
}

/// Registers the book and code faces from `assets/fonts/`. Like the Greek
/// face, they skip a pubspec `fonts:` entry because the benchmark pins that
/// file. A slow load is capped so it can never hold back the first card.
Future<void> loadRecallFonts() async {
  Future<void> family(String name, List<String> files) async {
    final loader = FontLoader(name);
    for (final file in files) {
      loader.addFont(rootBundle.load('assets/fonts/$file.ttf'));
    }
    await loader.load();
  }

  try {
    await Future.wait([
      family(RecallType.book, const [
        'STIXTwoText-Regular',
        'STIXTwoText-SemiBold',
        'STIXTwoText-Italic',
      ]),
      family(RecallType.mono, const ['IBMPlexMono-Regular']),
    ]).timeout(const Duration(seconds: 2));
  } catch (_) {}
}
