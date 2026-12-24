// Synthetic fields only; no services, stored cards, or personal data.
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';

/// How wide the only formula is really drawn, after any scaling down.
Future<double> _drawn(
  WidgetTester tester,
  String html, {
  bool balanced = false,
  bool tidy = false,
  bool selectable = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 344,
            child: CardFace(
              html: html,
              hasLatex: true,
              balanced: balanced,
              tidy: tidy,
              selectable: selectable,
              cacheKey: 'synthetic:even:$html',
              style: const TextStyle(fontSize: 18, height: 1.4),
            ),
          ),
        ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);
  final widths = [
    for (final element in find.byType(Math).evaluate())
      if (element.renderObject case final RenderBox box when box.hasSize)
        MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        ).width,
  ];
  return widths.reduce((a, b) => a > b ? a : b);
}

/// Setting a passage in even lines must not draw its formulas any smaller.
void main() {
  for (final (name, html) in [
    (
      'cases',
      r'\[\begin{cases} x_1 + x_2 + x_3 + x_4 + x_5 & n > 0 \\ y & n = 0 '
          r'\end{cases}\]',
    ),
    ('a long fraction', r'\[\dfrac{aaaaaaaaaaaaaa}{b}\]'),
    (
      'words around it',
      r'It is this: \[\begin{cases} x_1 + x_2 + x_3 + x_4 + x_5 & n > 0 \\ y '
          r'& n = 0 \end{cases}\]',
    ),
  ]) {
    for (final selectable in [false, true]) {
      testWidgets('$name, ${selectable ? 'selectable' : 'plain'}', (
        tester,
      ) async {
        final full = await _drawn(tester, html, selectable: selectable);
        expect(full, inInclusiveRange(344 * .65, 344), reason: 'a fair test');
        expect(
          await _drawn(tester, html, balanced: true, selectable: selectable),
          moreOrLessEquals(full, epsilon: .5),
        );
        expect(
          await _drawn(tester, html, tidy: true, selectable: selectable),
          moreOrLessEquals(full, epsilon: .5),
        );
      });
    }
  }
}
