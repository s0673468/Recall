import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:house_style/house_style.dart';

import '../../data/card_image_cache.dart';
import '../../domain/cloze.dart';
import '../../domain/inline_html.dart';
import 'card_image_scope.dart';
import 'greek_glosses.dart';
import 'package:flutter/foundation.dart' show listEquals;

/// Renders a note field. Anki content is light HTML, optionally with cloze
/// deletions and inline LaTeX delimited by `\( … \)`. The pipeline is:
///
///   1. split Anki cloze markup (`{{cN::…}}`) out first ([parseCloze]);
///   2. protect math from HTML tag scanning, then parse the supported
///      inline-HTML subset ([parseInlineHtml]) into styled spans
///      (bold/italic/colour/lists/…);
///   3. extract inline `\( … \)` math out of each text run and render it with
///      flutter_math_fork;
///   4. compose everything into a single `SelectableText.rich`.
///
/// Cloze deletions render as accent pills: hidden (`[…]`/`[hint]`) when
/// [revealCloze] is false (the front), revealed + highlighted when true (the
/// back). The Recall pipeline collapses a cloze note to a single card with no
/// per-index information, so *all* deletions are treated as active (Anki's
/// single-cloze fallback).
///
/// When a face carries display (block) math the client can't render inline, the
/// server-side [ReviewCard.latexSvg] is drawn via flutter_svg instead — a
/// defensive fallback (the column is empty in practice).
///
/// The composed rich text is memoized per mounted face. A parent rebuild that
/// leaves every input unchanged (a sync badge tick, a flag notice, a rating
/// lock) reuses the identical text widget, so inline HTML, cloze, and TeX are
/// not re-parsed and the paragraph is not laid out again.
class CardFace extends StatefulWidget {
  final String html;

  /// Earlier fields in reading order. Null for articles and search results.
  final List<String>? previousCardFields;
  final bool hasLatex;
  final TextStyle style;

  /// Raw `<svg …>` markup for display-math faces (usually null).
  final String? latexSvg;

  /// Reveal cloze deletions (the back face) instead of hiding them (the front).
  final bool revealCloze;

  /// Stable key (e.g. `"$cardId:front"`) for the parse-tree memo. Null disables
  /// caching (tests / one-off renders).
  final String? cacheKey;

  /// Whether the rendered face supports text selection. Disable this when the
  /// face fills a parent scroll view: SelectableText's internal gesture layer
  /// otherwise wins drags that start on the text instead of scrolling the page.
  final bool selectable;

  /// Short prompts and formulas read naturally when centered. Paragraph-like
  /// answers and primers need a stable left edge, so their callers opt into
  /// [TextAlign.start].
  final TextAlign textAlign;

  const CardFace({
    super.key,
    required this.html,
    this.previousCardFields,
    required this.hasLatex,
    required this.style,
    this.latexSvg,
    this.revealCloze = false,
    this.cacheKey,
    this.selectable = true,
    this.textAlign = TextAlign.center,
  });

  /// Math delimiters, as a single alternation with one capture group each:
  ///   group 1 — inline `\( … \)`
  ///   group 2 — display `\[ … \]`  (the backslash is REQUIRED, so literal
  ///             brackets like `E[X]`, `[CLS]`, `[32,10]` never match)
  ///   group 3 — display `$$ … $$`
  /// All branches are non-greedy so adjacent expressions don't merge.
  static final _mathRe = RegExp(
    r'\\\((.+?)\\\)|\\\[(.+?)\\\]|\$\$(.+?)\$\$',
    dotAll: true,
  );

  TextStyle get _readingStyle => style;

  @override
  State<CardFace> createState() => _CardFaceState();

  /// Whether [other] renders exactly the same face at the same width. The
  /// reveal flag only matters for cloze markup, so flipping a plain card does
  /// not rebuild its front.
  bool _rendersSameAs(CardFace other) {
    if (identical(this, other)) return true;
    if (!listEquals(previousCardFields, other.previousCardFields) ||
        html != other.html ||
        hasLatex != other.hasLatex ||
        latexSvg != other.latexSvg ||
        cacheKey != other.cacheKey ||
        selectable != other.selectable ||
        textAlign != other.textAlign ||
        style != other.style) {
      return false;
    }
    return revealCloze == other.revealCloze || !isCloze(html);
  }

  /// Display-math fallback: a LaTeX face with NO delimiter the client can
  /// render (`\( … \)`, `\[ … \]`, or `$$ … $$`), but a server-rendered SVG
  /// available. Whenever any renderable delimiter is present the client path
  /// wins. Empty in practice.
  bool get _usesSvgFallback {
    if (!hasLatex || latexSvg == null) return false;
    final hasRenderableMath =
        html.contains(r'\(') || html.contains(r'\[') || html.contains(r'$$');
    return !hasRenderableMath;
  }

  Widget _buildRichText(double maxWidth) {
    final previous = previousCardFields;
    final builder = _FaceSpans(
      style,
      revealCloze,
      previous == null ? null : GreekGlosses(),
    );
    // Use the same cloze and HTML parsing for earlier fields. Rebuilds and
    // memo hits on sibling faces must never affect which letters are new.
    if (previous != null) {
      for (final field in previous) {
        builder.build(field, maxWidth);
      }
    }
    final textSpan = TextSpan(
      style: _readingStyle,
      children: builder.build(html, maxWidth, cacheKey: cacheKey),
    );
    return selectable
        ? SelectableText.rich(textSpan, textAlign: textAlign)
        : Text.rich(textSpan, textAlign: textAlign);
  }
}

class _FaceSpans {
  final TextStyle style;
  final bool revealCloze;
  final GreekGlosses? greek;
  _FaceSpans(this.style, this.revealCloze, this.greek);

  List<InlineSpan> build(String html, double maxWidth, {String? cacheKey}) =>
      _trimSpans(
        isCloze(html)
            ? _buildClozeSpans(html, maxWidth, cacheKey)
            : _buildHtmlSpans(html, maxWidth, cacheKey: cacheKey),
      );

  TextSpan _gloss(String name) => TextSpan(
    text: ' ($name)',
    semanticsLabel: '',
    style: const TextStyle(color: HsColors.textSecondary),
  );

  /// Build spans for a plain (non-cloze) HTML string — the Spec-8 pipeline,
  /// reused for each cloze plain segment too.
  List<InlineSpan> _buildHtmlSpans(
    String html,
    double maxWidth, {
    String? cacheKey,
  }) {
    final spans = <InlineSpan>[];
    _appendHtmlSpans(spans, html, maxWidth, false, cacheKey: cacheKey);
    return spans;
  }

  /// Append an HTML string's spans (HTML nodes → math per text run) into
  /// [spans], threading [previousWasMath] so punctuation stays glued to math
  /// across segment boundaries. Returns the new previousWasMath.
  bool _appendHtmlSpans(
    List<InlineSpan> spans,
    String html,
    double maxWidth,
    bool previousWasMath, {
    String? cacheKey,
    bool trimEdges = true,
    TextStyle? baseStyle,
  }) {
    // TeX inequalities can look like HTML tags (e.g. `<b, c>`). Escape their
    // angle brackets before tag scanning; the parser decodes these entities
    // back into the same text run for math extraction below. Leave existing
    // entities alone so HTML-encoded math still decodes exactly once.
    final protectedHtml = html.contains('<')
        ? html.replaceAllMapped(
            CardFace._mathRe,
            (match) =>
                match.group(0)!.replaceAll('<', '&lt;').replaceAll('>', '&gt;'),
          )
        : html;
    // Cloze sub-segments (trimEdges:false) keep boundary breaks and aren't
    // cached; the whole-face non-cloze path caches with trimmed edges.
    final nodes = trimEdges
        ? parseInlineHtmlCached(protectedHtml, cacheKey: cacheKey)
        : parseInlineHtml(protectedHtml, trimEdges: false);
    var prevMath = previousWasMath;
    for (final node in nodes) {
      switch (node) {
        case HtmlText(:final text, :final style):
          prevMath = _appendTextWithMath(
            spans: spans,
            text: text,
            nodeStyle: style,
            maxWidth: maxWidth,
            previousWasMath: prevMath,
            baseStyle: baseStyle,
          );
        case HtmlBreak():
          spans.add(const TextSpan(text: '\n'));
          prevMath = false;
        case final HtmlImage img:
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _ImageFragment(node: img, style: style),
            ),
          );
          prevMath = false;
      }
    }
    return prevMath;
  }

  /// Build spans for a cloze face: split cloze deletions out, feed the plain
  /// segments through the HTML+math pipeline, and render each deletion as a
  /// pill (hidden or revealed per [revealCloze]).
  ///
  /// Each plain segment is HTML-parsed independently (the spec's "split cloze
  /// first, then feed segments through the HTML path"), so an HTML tag that
  /// *straddles* a deletion (e.g. `<b>before {{c1::x}} after</b>`) does not
  /// carry its styling across the boundary. Real cards don't wrap formatting
  /// around a deletion, so this is an accepted limitation of the composition.
  List<InlineSpan> _buildClozeSpans(
    String html,
    double maxWidth,
    String? cacheKey,
  ) {
    final nodes = parseClozeCached(html, cacheKey: cacheKey);
    final spans = <InlineSpan>[];
    var prevMath = false;
    for (final node in nodes) {
      switch (node) {
        case final ClozeText t:
          // Plain segments are small (cache the whole cloze parse, not each)
          // and keep boundary breaks so a <br> next to a deletion survives.
          prevMath = _appendHtmlSpans(
            spans,
            t.text,
            maxWidth,
            prevMath,
            trimEdges: false,
          );
        case final ClozeDeletion d:
          spans.add(_clozePillSpan(d, maxWidth));
          prevMath = false;
      }
    }
    return spans;
  }

  /// A single cloze deletion as an accent pill.
  InlineSpan _clozePillSpan(ClozeDeletion d, double maxWidth) {
    final pillStyle = style.copyWith(color: HsColors.accent);

    if (revealCloze) {
      final content = <InlineSpan>[];
      _appendClozeContent(content, d.content, maxWidth, pillStyle);
      if (content.isNotEmpty) {
        return WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: _ClozePill(
            child: Text.rich(TextSpan(style: pillStyle, children: content)),
          ),
        );
      }
      // Empty deletion → fall through to the placeholder label.
    }

    final hint = d.hint;
    final hintSpans = <InlineSpan>[];
    if (hint != null) {
      _appendHtmlSpans(
        hintSpans,
        '[$hint]',
        maxWidth,
        false,
        baseStyle: pillStyle,
      );
    }
    final label = hint == null
        ? Text('[…]', style: pillStyle)
        : Text.rich(TextSpan(style: pillStyle, children: hintSpans));
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: _ClozePill(child: label),
    );
  }

  /// Render a deletion's (recursively parsed) content, so a nested cloze shows
  /// as a nested pill and inner HTML/math still resolves.
  void _appendClozeContent(
    List<InlineSpan> spans,
    List<ClozeNode> content,
    double maxWidth,
    TextStyle pillStyle,
  ) {
    var prevMath = false;
    for (final node in content) {
      switch (node) {
        case final ClozeText t:
          prevMath = _appendHtmlSpans(
            spans,
            t.text,
            maxWidth,
            prevMath,
            trimEdges: false,
            baseStyle: pillStyle, // math inside the pill picks up the accent
          );
        case final ClozeDeletion nested:
          spans.add(_clozePillSpan(nested, maxWidth));
          prevMath = false;
      }
    }
  }

  /// Split one text run on inline math, appending styled `TextSpan`s and math
  /// `WidgetSpan`s. Returns whether the run ended on a math fragment (so the
  /// next run keeps leading punctuation glued to it).
  bool _appendTextWithMath({
    required List<InlineSpan> spans,
    required String text,
    required InlineStyle nodeStyle,
    required double maxWidth,
    required bool previousWasMath,
    TextStyle? baseStyle,
  }) {
    final resolved = _resolveStyle(nodeStyle);
    final mathBase = baseStyle ?? style;
    var last = 0;
    var prevMath = previousWasMath;

    void addText(String piece) {
      final cleaned = prevMath ? _keepLeadingPunctuationWithMath(piece) : piece;
      var start = 0;
      final glosses = greek;
      if (glosses != null) {
        for (final letter in glosses.text(cleaned)) {
          spans.add(
            TextSpan(
              text: cleaned.substring(start, letter.end),
              style: resolved,
            ),
          );
          spans.add(_gloss(letter.name));
          start = letter.end;
        }
      }
      if (start < cleaned.length) {
        spans.add(TextSpan(text: cleaned.substring(start), style: resolved));
      }
      prevMath = false;
    }

    for (final m in CardFace._mathRe.allMatches(text)) {
      if (m.start > last) addText(text.substring(last, m.start));
      // group 1 = inline `\( … \)`; groups 2/3 = display (`\[ … \]` / `$$ … $$`).
      final inline = m.group(1);
      final isDisplay = inline == null;
      final expression = inline ?? m.group(2) ?? m.group(3)!;
      final names = greek?.formula(expression) ?? '';
      if (isDisplay) {
        // Block math sits alone on its line so the parent's TextAlign.center
        // centers it: a `\n` before (unless already at line start) and after.
        if (!_atLineStart(spans)) spans.add(const TextSpan(text: '\n'));
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _MathFragment(
              expression: expression,
              fallback: m.group(0)!,
              maxWidth: maxWidth,
              style: mathBase.merge(resolved),
              display: true,
            ),
          ),
        );
        if (names.isNotEmpty) spans.add(_gloss(names));
        spans.add(const TextSpan(text: '\n'));
        prevMath = false; // ended on a newline — no punctuation gluing
      } else {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _MathFragment(
              expression: expression,
              fallback: m.group(0)!,
              maxWidth: maxWidth,
              style: mathBase.merge(resolved),
            ),
          ),
        );
        if (names.isNotEmpty) spans.add(_gloss(names));
        prevMath = names.isEmpty;
      }
      last = m.end;
    }
    if (last < text.length) addText(text.substring(last));
    return prevMath;
  }

  /// Turn the parsed [InlineStyle] into concrete text overrides layered over the
  /// ambient face style.
  TextStyle? _resolveStyle(InlineStyle s) {
    if (s.isPlain) return null;
    return TextStyle(
      fontWeight: s.bold ? FontWeight.w700 : null,
      fontStyle: s.italic ? FontStyle.italic : null,
      decoration: s.underline ? TextDecoration.underline : null,
      color: s.colorArgb == null ? null : Color(s.colorArgb!),
      fontFamily: s.code ? 'monospace' : null,
      fontFeatures: [
        if (s.subscript) const FontFeature.subscripts(),
        if (s.superscript) const FontFeature.superscripts(),
      ],
    );
  }

  /// Collapse a trailing newline and a leading one so block breaks don't leave
  /// blank first/last lines.
  static List<InlineSpan> _trimSpans(List<InlineSpan> spans) {
    if (spans.isEmpty) return spans;
    var start = 0;
    var end = spans.length;
    bool isNewline(InlineSpan s) => s is TextSpan && s.text == '\n';
    while (start < end && isNewline(spans[start])) {
      start++;
    }
    while (end > start && isNewline(spans[end - 1])) {
      end--;
    }
    return spans.sublist(start, end);
  }

  /// Whether the next span would start a fresh line: nothing emitted yet, or the
  /// previous span is a text run ending in a newline. A WidgetSpan (math / image
  /// / pill) counts as mid-line.
  static bool _atLineStart(List<InlineSpan> spans) {
    if (spans.isEmpty) return true;
    final last = spans.last;
    if (last is TextSpan) {
      final t = last.text;
      return t != null && t.endsWith('\n');
    }
    return false;
  }

  static String _keepLeadingPunctuationWithMath(String s) {
    return s.replaceFirstMapped(
      RegExp(r'^\s*([.,;:!?])'),
      (m) => '⁠${m.group(1)}',
    );
  }
}

class _CardFaceState extends State<CardFace> {
  CardFace? _memoFace;
  double? _memoWidth;
  Widget? _memo;

  @override
  Widget build(BuildContext context) {
    final face = widget;
    if (face._usesSvgFallback) {
      return _SvgFace(svg: face.latexSvg!, style: face._readingStyle);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : double.infinity;
        final memo = _memo;
        final memoFace = _memoFace;
        if (memo != null &&
            memoFace != null &&
            _memoWidth == maxWidth &&
            face._rendersSameAs(memoFace)) {
          return memo;
        }
        final built = face._buildRichText(maxWidth);
        _memoFace = face;
        _memoWidth = maxWidth;
        _memo = built;
        return built;
      },
    );
  }
}

/// Registers the Greek sans used by inline math. Loaded at start-up from the
/// existing `assets/fonts/` folder instead of a pubspec `fonts:` entry, so the
/// pinned benchmark manifest stays unchanged. If loading fails, Greek letters
/// fall back to a system face; layout keeps the TeX metrics either way. A
/// slow load (web) is capped so it cannot hold back the first screen.
Future<void> loadRecallGreekMathFont() async {
  try {
    await (FontLoader('packages/flutter_math_fork/KaTeX_RecallGreekSans')
          ..addFont(rootBundle.load('assets/fonts/NotoSans-Greek-Regular.ttf')))
        .load()
        .timeout(const Duration(seconds: 2));
  } catch (_) {}
}

/// Flutter Math looks up metrics before choosing a glyph family. In 0.7.4,
/// the Math-Italic table only adds lowercase Greek after SansSerif-Regular.
/// Keep those TeX metrics for layout and draw the glyphs with Recall's sans.
class _GreekSansFallback extends FontOptions {
  const _GreekSansFallback() : super(fontFamily: 'RecallGreekSans');

  @override
  String get fontName => 'Math-Italic';
}

class _MathFragment extends StatelessWidget {
  final String expression;
  final String fallback;
  final double maxWidth;
  final TextStyle style;

  /// Block math (`\[ … \]` / `$$ … $$`): rendered in [MathStyle.display] and
  /// NOT line-broken. Inline math stays [MathStyle.text] with `texBreak()`.
  final bool display;

  const _MathFragment({
    required this.expression,
    required this.fallback,
    required this.maxWidth,
    required this.style,
    this.display = false,
  });

  static final _operatorNameRe = RegExp(r'\\operatorname\{([^{}]+)\}');
  static final _varphiRe = RegExp(r'\\varphi(?![a-zA-Z])');
  static final _leadingDisplayStyleRe = RegExp(r'^\s*\\displaystyle\s*');
  static final _sizedDelimiterRe = RegExp(
    r'\\(?:left|right)(?:\s*\.|(?=[\(\)\[\]\{\}\|\\]))',
  );
  static const _layoutBreakMacros = <String>[
    r'\mathop',
    r'\frac',
    r'\sum',
    r'\prod',
    r'\int',
    r'\min',
    r'\max',
  ];
  static const _binaryBreakMacros = <String>[
    r'\odot',
    r'\cdot',
    r'\times',
    r'\pm',
    r'\mp',
  ];

  @override
  Widget build(BuildContext context) {
    // flutter_math_fork treats \operatorname as a function that consumes the
    // following group. Valid LaTeX such as `\operatorname{clip}\left(…\right)`
    // therefore fails because `\left` is mistaken for that argument. Render
    // the name as an upright math operator instead; the visual semantics are
    // the same and the source card remains untouched.
    final requestedDisplayStyle = _leadingDisplayStyleRe.hasMatch(expression);
    var normalizedExpression = expression
        .replaceFirst(_leadingDisplayStyleRe, '')
        .replaceAllMapped(
          _operatorNameRe,
          (match) => '\\mathop{\\mathrm{${match.group(1)}}}',
        );
    final hasEnvironment = normalizedExpression.contains(r'\begin{');
    if (!hasEnvironment) {
      // Sized delimiter groups are indivisible in flutter_math_fork's break
      // tree. Ordinary delimiters keep the same meaning while allowing the
      // expression inside them to wrap on a narrow card. TeX's dot delimiter
      // is invisible, so remove it along with its sizing command.
      normalizedExpression = normalizedExpression.replaceAll(
        _sizedDelimiterRe,
        '',
      );
    }
    final mathStyle = (display || requestedDisplayStyle)
        ? MathStyle.display
        : MathStyle.text;
    // Use sans faces for reading-weight math, including lowercase Greek.
    final inline = mathStyle == MathStyle.text;
    final inlineSize = (style.fontSize ?? HsType.reading.fontSize!) * 1.12;
    final useReadingWeight =
        inline &&
        (style.fontWeight == null || style.fontWeight == FontWeight.normal) &&
        !MediaQuery.boldTextOf(context);
    if (useReadingWeight) {
      // The bundled sans draws \phi and \varphi with the same outline. Keep
      // \varphi on KaTeX's math italic (as before) so the two stay distinct:
      // \mathit drops the sans fallback and falls back to KaTeX_Math.
      normalizedExpression = normalizedExpression.replaceAll(
        _varphiRe,
        r'{\mathit{\varphi}}',
      );
    }
    final inlineOptions = useReadingWeight
        ? MathOptions(
            style: mathStyle,
            fontSize: inlineSize,
            color: style.color ?? DefaultTextStyle.of(context).style.color!,
            mathFontOptions: const FontOptions(
              fontFamily: 'SansSerif',
              fallback: [_GreekSansFallback()],
            ),
          )
        : null;
    Math buildMath(String source) => Math.tex(
      source,
      options: inlineOptions,
      textStyle: inline ? style.copyWith(fontSize: inlineSize) : style,
      // WidgetSpan already applies the paragraph's accessibility text scale.
      // Letting Math read MediaQuery here would apply that scale twice.
      textScaleFactor: 1,
      mathStyle: mathStyle,
      onErrorFallback: (_) => Text(
        fallback,
        style: style,
        textScaler: TextScaler.noScaling,
        textAlign: TextAlign.center,
        softWrap: true,
      ),
    );
    final math = buildMath(normalizedExpression);

    if (!maxWidth.isFinite) {
      return math;
    }

    if (math.parseError != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Text(
          fallback,
          style: style,
          textScaler: TextScaler.noScaling,
          textAlign: TextAlign.center,
          softWrap: true,
        ),
      );
    }

    if (hasEnvironment) {
      return _BoundedMathPart(part: math, maxWidth: maxWidth);
    }

    // Keep an expression together when it fits. The renderer computes TeX
    // spacing from adjacent atoms, which are lost at eager line breaks.
    Widget wrappedMath() {
      final parts = [
        for (final source in _splitForNarrowLayout(normalizedExpression))
          ...buildMath(source).texBreak().parts,
      ];
      if (parts.isEmpty) {
        return _BoundedMathPart(part: math, maxWidth: maxWidth);
      }
      if (parts.length == 1) {
        return _BoundedMathPart(part: parts.single, maxWidth: maxWidth);
      }
      return Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: HsSpace.grid,
        children: [
          for (final part in parts)
            _BoundedMathPart(part: part, maxWidth: maxWidth),
        ],
      );
    }

    // Keep the existing break layout for explicitly display-style inline math.
    if (requestedDisplayStyle) return wrappedMath();
    return _MathLine(
      children: [
        math,
        LayoutBuilder(
          builder: (_, constraints) => constraints.maxWidth == 0
              ? const SizedBox.shrink()
              : wrappedMath(),
        ),
      ],
    );
  }

  static List<String> _splitForNarrowLayout(String source) {
    final parts = <String>[];
    final current = StringBuffer();
    var braceDepth = 0;
    var index = 0;

    void flush() {
      final value = current.toString().trim();
      if (value.isNotEmpty) parts.add(value);
      current.clear();
    }

    String? macroAt(List<String> macros) {
      for (final macro in macros) {
        if (!source.startsWith(macro, index)) continue;
        final end = index + macro.length;
        // TeX control words consume every following ASCII letter. A prefix
        // match would rewrite \cdots as \cdot + s, or \pmod as \pm + od.
        if (end == source.length || !_isAsciiLetter(source.codeUnitAt(end))) {
          return macro;
        }
      }
      return null;
    }

    while (index < source.length) {
      final char = source[index];
      if (char == '{') {
        braceDepth++;
      } else if (char == '}' && braceDepth > 0) {
        braceDepth--;
      }

      if (braceDepth == 0) {
        final binary = macroAt(_binaryBreakMacros);
        if (binary != null) {
          flush();
          parts.add(binary);
          index += binary.length;
          continue;
        }

        final layout = macroAt(_layoutBreakMacros);
        if (layout != null && current.isNotEmpty) flush();

        if (char == '=' || char == '<' || char == '>') {
          flush();
          parts.add(char);
          index++;
          continue;
        }
        if (char == ',') {
          current.write(char);
          index++;
          if (source.startsWith(r'\;', index)) {
            current.write(r'\;');
            index += 2;
          }
          flush();
          continue;
        }
      }

      current.write(char);
      index++;
    }
    flush();
    return parts.isEmpty ? [source] : parts;
  }

  static bool _isAsciiLetter(int code) =>
      (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a);
}

/// Lays out the TeX line at its natural size before building a wrapped version.
class _MathLine extends MultiChildRenderObjectWidget {
  const _MathLine({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMathLine();
}

class _MathLineParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderMathLine extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  RenderBox? _visible;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _MathLineParentData) {
      child.parentData = _MathLineParentData();
    }
  }

  @override
  void performLayout() {
    final line = firstChild!;
    final wrapping = lastChild!;
    line.layout(const BoxConstraints(), parentUsesSize: true);
    final fits = line.size.width <= constraints.maxWidth;
    wrapping.layout(
      fits ? BoxConstraints.tight(Size.zero) : constraints.loosen(),
      parentUsesSize: true,
    );
    final visible = fits ? line : wrapping;
    _visible = visible;
    size = constraints.constrain(visible.size);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      _visible?.getDistanceToActualBaseline(baseline);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_visible case final visible?) visitor(visible);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_visible case final visible?) context.paintChild(visible, offset);
  }
}

class _BoundedMathPart extends StatelessWidget {
  final Math part;
  final double maxWidth;

  const _BoundedMathPart({required this.part, required this.maxWidth});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(mainAxisSize: MainAxisSize.min, children: [part]),
    ),
  );
}

/// The accent-tinted pill wrapping a cloze deletion — a placeholder (`[…]` /
/// `[hint]`) when hidden, or the revealed answer when shown. Recall's yellow
/// accent from the house kit at muted strength, per the design tokens.
class _ClozePill extends StatelessWidget {
  final Widget child;
  const _ClozePill({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: HsSpace.relatedLines,
        vertical: HsSpace.grid,
      ),
      decoration: BoxDecoration(
        color: HsColors.accentWash,
        borderRadius: BorderRadius.circular(HsRadius.chip),
        border: Border.all(color: HsColors.accent.withValues(alpha: 0.35)),
      ),
      child: child,
    );
  }
}

/// A note image. Relative Anki media shows the existing "media not synced"
/// chip. Remote media loads independently of the rest of the card.
class _ImageFragment extends StatelessWidget {
  final HtmlImage node;
  final TextStyle style;

  const _ImageFragment({required this.node, required this.style});

  @override
  Widget build(BuildContext context) {
    final Widget image;
    if (node.synced) {
      final placeholder = _chip(
        icon: Icons.broken_image_outlined,
        label: 'image unavailable',
      );
      final scope = CardImageScope.maybeOf(context);
      final owner = scope?.owner;
      image = scope == null || owner == null
          ? placeholder
          : _CachedCardImage(
              key: ValueKey((
                scope.cache,
                CardImageCache.imageKey(owner, node.url!),
              )),
              cache: scope.cache,
              owner: owner,
              url: node.url!,
              placeholder: placeholder,
            );
    } else {
      image = _chip(
        icon: Icons.image_not_supported_outlined,
        label: 'media not synced',
      );
    }

    final alt = node.alt;
    if (alt == null) return image;
    if (alt.isEmpty) return ExcludeSemantics(child: image);
    return Semantics(
      label: alt,
      image: true,
      excludeSemantics: true,
      child: image,
    );
  }

  Widget _chip({required IconData icon, required String label}) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: HsSpace.relatedLines,
        vertical: HsSpace.grid,
      ),
      decoration: BoxDecoration(
        color: HsColors.raised,
        borderRadius: BorderRadius.circular(HsRadius.chip),
        border: Border.all(color: HsColors.rule),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: HsColors.textMuted),
          const SizedBox(width: HsSpace.grid),
          Text(label, style: HsType.caption),
        ],
      ),
    );
  }
}

class _CachedCardImage extends StatefulWidget {
  const _CachedCardImage({
    super.key,
    required this.cache,
    required this.owner,
    required this.url,
    required this.placeholder,
  });

  final CardImageCache cache;
  final String owner;
  final String url;
  final Widget placeholder;

  @override
  State<_CachedCardImage> createState() => _CachedCardImageState();
}

class _CachedCardImageState extends State<_CachedCardImage> {
  late final _bytes = widget.cache.load(widget.owner, widget.url);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null) return widget.placeholder;
      return Image.memory(
        bytes,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        frameBuilder: (_, child, frame, _) =>
            frame == null ? widget.placeholder : child,
        errorBuilder: (_, _, _) => widget.placeholder,
      );
    },
  );
}

/// Renders the server-side display-math SVG, tinted to the face colour (Anki
/// LaTeX SVGs are monochrome black-on-transparent) and constrained to the card.
class _SvgFace extends StatelessWidget {
  final String svg;
  final TextStyle style;

  const _SvgFace({required this.svg, required this.style});

  @override
  Widget build(BuildContext context) {
    final tint = style.color ?? HsColors.textPrimary;
    final fallbackSize = HsType.section.fontSize!;
    final readableHeight =
        2.0 * math.max(fallbackSize, style.fontSize ?? fallbackSize);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : double.infinity;
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SvgPicture.string(
              svg,
              height: readableHeight,
              fit: BoxFit.contain,
              colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
              placeholderBuilder: (_) =>
                  Text(_svgError, textAlign: TextAlign.center, style: style),
            ),
          ),
        );
      },
    );
  }

  static const _svgError = '⋯';
}
