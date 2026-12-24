import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:health_anki_flutter/features/review/data/card_image_cache.dart';
import 'package:health_anki_flutter/features/review/data/card_image_disk.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';
import 'package:health_anki_flutter/theme/recall_type.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_image_scope.dart';

class _FixtureImageDisk implements CardImageDisk {
  final Uint8List png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII=',
  );

  @override
  Future<Uint8List?> read(String owner, String key) async => png;

  @override
  Future<void> write(String owner, String key, Uint8List bytes) async =>
      throw StateError('A cached fixture image requires no writes.');

  @override
  Future<void> clear(String owner) async {}
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(
    body: Center(child: SizedBox(width: 320, child: child)),
  ),
);

Finder _mathGlyph(String glyph) => find.byWidgetPredicate(
  (widget) => widget is RichText && (widget.text as TextSpan).text == glyph,
  description: 'math glyph $glyph',
);

String? _glyphFont(WidgetTester tester, String glyph) =>
    tester.widget<RichText>(_mathGlyph(glyph)).text.style?.fontFamily;

void main() {
  testWidgets('inline and display maths share TeX’s own letters', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const CardFace(
          html:
              r'For \(\alpha\), compare \(\beta_1 + \theta\).'
              r' Then read $$\lambda x$$.',
          hasLatex: true,
          style: TextStyle(fontSize: 18, color: Colors.white),
          selectable: false,
        ),
      ),
    );

    // λ and x stand in the display formula, the others in the sentence.
    final letters = {
      for (final glyph in ['α', 'β', 'θ', 'λ', 'x']) _glyphFont(tester, glyph),
    };
    expect(letters.single, contains('KaTeX'));
    expect(_glyphFont(tester, '1'), _glyphFont(tester, '+'));
    expect(
      tester.getBottomLeft(_mathGlyph('1')).dy,
      greaterThan(tester.getBottomLeft(_mathGlyph('β')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  test('the book and code faces are bundled and load', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final face in const [
      'packages/house_style/fonts/STIXTwoText-Regular',
      'packages/house_style/fonts/STIXTwoText-SemiBold',
      'packages/house_style/fonts/STIXTwoText-Italic',
      'assets/fonts/IBMPlexMono-Regular',
    ]) {
      final data = await rootBundle.load('$face.ttf');
      expect(data.lengthInBytes, greaterThan(10000));
    }
    await loadRecallFonts();
  });

  testWidgets('inline \\phi and \\varphi keep distinct shapes', (tester) async {
    await tester.pumpWidget(
      _host(
        const CardFace(
          html: r'Compare \(\phi\) with \(\varphi_1\) and \(\varphi\).',
          hasLatex: true,
          style: TextStyle(fontSize: 18, color: Colors.white),
          selectable: false,
        ),
      ),
    );

    // Two characters, both from the TeX face, which draws them differently.
    expect(_mathGlyph('\u03d5'), findsOneWidget);
    expect(
      _glyphFont(tester, '\u03d5'),
      'packages/flutter_math_fork/KaTeX_Math',
    );
    for (final element in _mathGlyph('\u03c6').evaluate()) {
      expect(
        (element.widget as RichText).text.style?.fontFamily,
        'packages/flutter_math_fork/KaTeX_Math',
      );
    }
    expect(_mathGlyph('\u03c6'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('bold inline Greek keeps the same math face', (tester) async {
    Future<void> pumpGreek(String html, {required bool boldText}) =>
        tester.pumpWidget(
          _host(
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(boldText: boldText),
                child: CardFace(
                  html: html,
                  hasLatex: true,
                  style: const TextStyle(fontSize: 18, color: Colors.white),
                  selectable: false,
                ),
              ),
            ),
          ),
        );

    await pumpGreek(r'<b>\(\alpha\)</b>', boldText: false);
    expect(_glyphFont(tester, 'α'), 'packages/flutter_math_fork/KaTeX_Math');

    await pumpGreek(r'\(\alpha\)', boldText: true);
    expect(_glyphFont(tester, 'α'), 'packages/flutter_math_fork/KaTeX_Math');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'inline math has TeX spacing, reading color and a baseline at 2x',
    (tester) async {
      const color = Color(0xffbcc4c7);

      Future<void> pumpMath(String expression) => tester.pumpWidget(
        _host(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: CardFace(
                html: 'In the equation \\($expression\\), each term matters.',
                hasLatex: true,
                style: const TextStyle(fontSize: 18, color: color),
                selectable: false,
              ),
            ),
          ),
        ),
      );

      Future<double> mathWidth(String expression) async {
        await pumpMath(expression);
        final math = find.byType(Math);
        expect(math, findsOneWidget);
        // Every sign is drawn in the ink and weight of the words around it.
        final signs = tester.widgetList<RichText>(
          find.descendant(of: math, matching: find.byType(RichText)),
        );
        expect(signs, isNotEmpty);
        for (final sign in signs) {
          final drawn = sign.text.style!;
          expect(drawn.color, color);
          expect(drawn.fontWeight ?? FontWeight.normal, FontWeight.normal);
          expect(drawn.fontFamily, contains('KaTeX'));
        }
        final richText = tester.widget<Text>(
          find
              .descendant(
                of: find.byType(CardFace),
                matching: find.byType(Text),
              )
              .first,
        );
        final span = (richText.textSpan! as TextSpan).children!
            .whereType<WidgetSpan>()
            .single;
        expect(span.alignment, PlaceholderAlignment.baseline);
        expect(span.baseline, TextBaseline.alphabetic);
        expect(tester.takeException(), isNull);
        return tester.getSize(math).width;
      }

      final x = await mathWidth('x');
      final y = await mathWidth('y');
      for (final operator in ['=', '+']) {
        final operatorWidth = await mathWidth(operator);
        expect(
          await mathWidth('x${operator}y'),
          greaterThan(x + operatorWidth + y),
        );
      }

      await pumpMath(List.filled(8, 'x=y+z').join('+'));
      final wrapped = find.byType(Wrap);
      expect(wrapped, findsOneWidget);
      expect(tester.getSize(wrapped).width * 2, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    },
  );

  group('CardFace rich HTML', () {
    testWidgets('absolute https <img> renders the signed-in owner image', (
      tester,
    ) async {
      const owner = 'sample-owner';
      final cache = CardImageCache(
        disk: _FixtureImageDisk(),
        fetch: (_) async => throw StateError('The fixture is offline.'),
      )..activate(owner);
      await tester.pumpWidget(
        _host(
          CardImageScope(
            cache: cache,
            owner: owner,
            child: const CardFace(
              html: 'see <img src="https://x.test/a.png"> here',
              hasLatex: false,
              style: TextStyle(fontSize: 18),
            ),
          ),
        ),
      );
      await tester.pump();
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, isA<MemoryImage>());
      expect(tester.takeException(), isNull);
    });

    testWidgets('relative <img> shows a "picture isn’t here" chip', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'x <img src="paste.jpg"> y',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      expect(find.text('Picture isn’t here'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('CardFace latex_svg fallback', () {
    testWidgets('display math with latex_svg now renders client-side', (
      tester,
    ) async {
      // Broadened guard: whenever the html carries a renderable delimiter
      // (here `\[ … \]`) the client math path wins even when an SVG is present,
      // so the server SVG is no longer used.
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">'
          '<rect width="10" height="10"/></svg>';
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'\[ E = mc^2 \]',
            hasLatex: true,
            latexSvg: svg,
            style: TextStyle(fontSize: 18, color: Colors.white),
          ),
        ),
      );
      expect(find.byType(SvgPicture), findsNothing);
      expect(find.byType(Math), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('display math with no SVG renders in display style', (
      tester,
    ) async {
      // Pins the fix: `\[ … \]` without an SVG used to fall back to raw literal
      // text; it must now render as a display-style Math widget.
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'\[ E = mc^2 \]',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      expect(find.byType(SvgPicture), findsNothing);
      final maths = tester.widgetList<Math>(find.byType(Math));
      expect(maths, isNotEmpty);
      expect(
        maths.every((math) => math.mathStyle == MathStyle.display),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('SVG is still used when NO renderable delimiter is present', (
      tester,
    ) async {
      // A latex face whose html has none of `\(`, `\[`, `$$` still falls back to
      // the server SVG (the defensive path is preserved).
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">'
          '<rect width="10" height="10"/></svg>';
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'E = mc^2',
            hasLatex: true,
            latexSvg: svg,
            style: TextStyle(fontSize: 18, color: Colors.white),
          ),
        ),
      );
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('CardFace display math', () {
    testWidgets(r'inline \displaystyle with subscripts stays renderable', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html:
                r'\(\displaystyle h_t=\tanh('
                r'W_{hh}h_{t-1}+W_{xh}x_t+b_h)\)',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );

      expect(find.byType(Math), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets(r'long \displaystyle math wraps without horizontal scrolling', (
      tester,
    ) async {
      const raw =
          r'\(\displaystyle J(\theta) = \mathbb{E}_{x,\{y_i\}}'
          r'\left[\frac{1}{G}\sum_{i=1}^{G} '
          r'\min\left(\frac{\pi_\theta(y_i\mid x)}'
          r'{\pi_{\theta_{\text{old}}}(y_i\mid x)} A_i,\; '
          r'\operatorname{clip}\left(\frac{\pi_\theta(y_i\mid x)}'
          r'{\pi_{\theta_{\text{old}}}(y_i\mid x)},\, '
          r'1-\epsilon,\, 1+\epsilon\right) A_i\right)\right]\)';
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: raw,
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );

      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(find.byType(Wrap), findsOneWidget);
      final maths = tester.widgetList<Math>(find.byType(Math)).toList();
      expect(maths.length, greaterThan(1));
      expect(maths.every((math) => math.parseError == null), isTrue);
      expect(find.text(raw), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(r'SwiGLU display-style equation wraps at operators', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html:
                r'\(\displaystyle \operatorname{SwiGLU}'
                r'(x,W_{\text{gate}},W_{\text{up}})='
                r'\operatorname{SiLU}(xW_{\text{gate}})'
                r'\odot(xW_{\text{up}})\)',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );

      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(find.byType(Wrap), findsOneWidget);
      expect(find.byType(Math), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets(r'arrow commands are not mistaken for sized delimiters', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'\(a\leftarrow b\rightarrow c\)',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );

      final maths = tester.widgetList<Math>(find.byType(Math));
      expect(maths, isNotEmpty);
      expect(maths.every((math) => math.parseError == null), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('converted display math with matrices stays renderable', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html:
                r'\(\det(A)=1\cdot4-2\cdot3=-2\)<br>'
                r'\(\displaystyle A^{-1}=\frac{1}{-2}'
                r'\begin{pmatrix}4&-2\\-3&1\end{pmatrix}'
                r'=\begin{pmatrix}-2&1\\\frac{3}{2}&-\frac{1}{2}'
                r'\end{pmatrix}\)',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );

      expect(find.byType(Math), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets(r'$$ … $$ renders a Math widget in display style', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'$$\frac{a}{b}$$',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      final maths = tester.widgetList<Math>(find.byType(Math));
      expect(maths, isNotEmpty);
      expect(
        maths.every((math) => math.mathStyle == MathStyle.display),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(r'\[ … \] renders a Math widget in display style', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'\[ \int_0^1 x\,dx \]',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      final maths = tester.widgetList<Math>(find.byType(Math));
      expect(maths, isNotEmpty);
      expect(
        maths.every((math) => math.mathStyle == MathStyle.display),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('display fragment sits on its own line', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'before \[ x \] after',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      final plain = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .textSpan!
          .toPlainText();
      // The WidgetSpan renders as U+FFFC; assert a newline directly before and
      // after it, i.e. the fragment is alone on its line.
      const obj = '￼';
      expect(plain, contains('\n$obj\n'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('literal brackets stay verbatim text (no Math widget)', (
      tester,
    ) async {
      for (final literal in ['E[X]', '[CLS]', '[32,10]']) {
        await tester.pumpWidget(
          _host(
            CardFace(
              html: 'value $literal here',
              hasLatex: false,
              style: const TextStyle(fontSize: 18),
            ),
          ),
        );
        final plain = tester
            .widget<SelectableText>(find.byType(SelectableText))
            .textSpan!
            .toPlainText();
        expect(plain, contains(literal));
        expect(find.byType(Math), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('a lone literal dollar sign stays literal', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'costs $5 and $6',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      final plain = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .textSpan!
          .toPlainText();
      expect(plain, r'costs $5 and $6');
      expect(find.byType(Math), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mixed inline and display math in one face', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'inline \(a+b\) then block \[ c^2 \] done',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
          ),
        ),
      );
      // Inline `texBreak()` may split one expression into several Math widgets,
      // so assert on the set of styles rather than an exact count: both an
      // inline (text) and a block (display) fragment must be present.
      final maths = tester.widgetList<Math>(find.byType(Math)).toList();
      final styles = maths.map((m) => m.mathStyle).toSet();
      expect(
        styles,
        containsAll(<MathStyle>[MathStyle.text, MathStyle.display]),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('display math inside a revealed cloze segment', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'The identity is {{c1::\[ e^{i\pi}+1=0 \]}}.',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
            revealCloze: true,
          ),
        ),
      );
      final maths = tester.widgetList<Math>(find.byType(Math));
      expect(maths, isNotEmpty);
      expect(
        maths.every((math) => math.mathStyle == MathStyle.display),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('CardFace cloze', () {
    testWidgets('front hides the deletion, keeps surrounding text', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'The {{c1::mitochondria}} is the powerhouse.',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
            revealCloze: false,
          ),
        ),
      );
      expect(find.textContaining('mitochondria'), findsNothing); // hidden
      expect(find.textContaining('powerhouse'), findsOneWidget); // plain kept
      expect(find.textContaining('…'), findsOneWidget); // the [ … ] pill
      expect(tester.takeException(), isNull);
    });

    testWidgets('back reveals the deletion in a pill', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'The {{c1::mitochondria}} is the powerhouse.',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
            revealCloze: true,
          ),
        ),
      );
      expect(find.textContaining('mitochondria'), findsOneWidget); // revealed
      expect(tester.takeException(), isNull);
    });

    testWidgets('front shows the hint instead of the answer', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'ATP is {{c1::adenosine triphosphate::energy molecule}}.',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
            revealCloze: false,
          ),
        ),
      );
      expect(find.textContaining('energy molecule'), findsOneWidget); // hint
      expect(find.textContaining('adenosine'), findsNothing); // answer hidden
      expect(tester.takeException(), isNull);
    });

    testWidgets('all deletions hidden on front (fallback all-cloze mode)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html:
                'axes: {{c1::parameters}}, {{c2::training time}}, '
                '{{c3::dataset size}}',
            hasLatex: false,
            style: TextStyle(fontSize: 16),
            revealCloze: false,
          ),
        ),
      );
      for (final answer in ['parameters', 'training time', 'dataset size']) {
        expect(find.textContaining(answer), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('cloze composes with inline math on the front', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'The {{c1::derivative}} of \(x^2\) is \(2x\).',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
            revealCloze: false,
          ),
        ),
      );
      expect(find.textContaining('derivative'), findsNothing); // cloze hidden
      expect(find.byType(Math), findsWidgets); // math still rendered
      expect(tester.takeException(), isNull);
    });

    testWidgets('malformed cloze renders literally, never throws', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'unclosed {{c1::mito and more text',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
            revealCloze: false,
          ),
        ),
      );
      final selectable = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      expect(selectable.textSpan!.toPlainText(), contains('{{c1::mito'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('back reveals every deletion of a multi-cloze face', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html:
                'axes: {{c1::parameters}}, {{c2::training time}}, '
                '{{c3::dataset size}}',
            hasLatex: false,
            style: TextStyle(fontSize: 16),
            revealCloze: true,
          ),
        ),
      );
      for (final answer in ['parameters', 'training time', 'dataset size']) {
        expect(find.textContaining(answer), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('a <br> next to a deletion survives (line break kept)', (
      tester,
    ) async {
      // Note 507's shape: block breaks interleaved with clozes. Per-segment
      // HTML parsing must not trim the boundary <br>.
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: '1. {{c1::a}}<br>2. {{c2::b}}<br>3. {{c3::c}}',
            hasLatex: false,
            style: TextStyle(fontSize: 16),
            revealCloze: false,
          ),
        ),
      );
      final plain = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .textSpan!
          .toPlainText();
      expect('\n'.allMatches(plain).length, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a revealed gap keeps its bold words bold', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: 'The {{c1::<b>powerhouse</b>}} of the cell.',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
            revealCloze: true,
          ),
        ),
      );
      FontWeight? bold;
      void visit(InlineSpan s) {
        if (s is TextSpan) {
          if (s.text == 'powerhouse') bold = s.style?.fontWeight;
          s.children?.forEach(visit);
        }
      }

      for (final t in tester.widgetList<Text>(find.byType(Text))) {
        final span = t.textSpan;
        if (span != null) visit(span);
      }
      expect(bold!.value, greaterThan(FontWeight.normal.value));
      expect(tester.takeException(), isNull);
    });

    testWidgets('documents: HTML straddling a deletion does not carry across', (
      tester,
    ) async {
      // Known, accepted limitation: each plain segment is HTML-parsed
      // independently, so <b> opened before a deletion and closed after it only
      // bolds the leading segment. Real cards don't wrap formatting around a
      // deletion. This test pins the current behavior so a change is deliberate.
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: '<b>bold before {{c1::x}} bold after</b>',
            hasLatex: false,
            style: TextStyle(fontSize: 18),
            revealCloze: false,
          ),
        ),
      );
      FontWeight? weightOf(String text) {
        FontWeight? found;
        void visit(InlineSpan s) {
          if (s is TextSpan) {
            if ((s.text ?? '').contains(text)) found = s.style?.fontWeight;
            s.children?.forEach(visit);
          }
        }

        visit(
          tester.widget<SelectableText>(find.byType(SelectableText)).textSpan!,
        );
        return found;
      }

      final normal = FontWeight.normal.value;
      expect(weightOf('bold before')!.value, greaterThan(normal));
      expect((weightOf('bold after') ?? FontWeight.normal).value, normal);
      expect(tester.takeException(), isNull);
    });

    testWidgets('revealed pill renders inner inline math', (tester) async {
      await tester.pumpWidget(
        _host(
          const CardFace(
            html: r'The area is {{c1::\(\pi r^2\)}}.',
            hasLatex: true,
            style: TextStyle(fontSize: 18),
            revealCloze: true,
          ),
        ),
      );
      expect(find.byType(Math), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('ReviewCard.latexSvg snapshot compatibility', () {
    test('old snapshot JSON without latex_svg still loads', () {
      final card = ReviewCard.fromJson({
        'id': 1,
        'guid': 'g1',
        'deck_id': 1,
        'front': 'f',
        'back': 'b',
        'has_latex': false,
        'stability': 1.0,
        'difficulty': 1.0,
        'due': null,
        'state': 0,
        'reps': 0,
        'lapses': 0,
        'last_review': null,
      });
      expect(card.latexSvg, isNull);
    });

    test('round-trips latexSvg when present', () {
      final card = ReviewCard.fromJson({
        'id': 2,
        'guid': 'g2',
        'deck_id': 1,
        'front': 'f',
        'back': 'b',
        'has_latex': true,
        'state': 0,
        'reps': 0,
        'lapses': 0,
        'latex_svg': '<svg/>',
      });
      expect(card.latexSvg, '<svg/>');
      expect(card.toJson()['latex_svg'], '<svg/>');
    });

    test('jsonb map/list latex_svg is coerced to the first svg string', () {
      final card = ReviewCard.fromRow({
        'id': 3,
        'guid': 'g3',
        'state': 0,
        'reps': 0,
        'lapses': 0,
        'notes': {
          'deck_id': 1,
          'front': 'f',
          'back': 'b',
          'has_latex': true,
          'latex_svg': {'0': '<svg id="a"/>'},
        },
      });
      expect(card.latexSvg, '<svg id="a"/>');
    });
  });
}
