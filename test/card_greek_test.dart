import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';

void main() {
  testWidgets('only new letters follow an intact formula and its answer', (
    tester,
  ) async {
    Future<InlineSpan> face(String html, List<String>? previous) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CardFace(
              html: html,
              previousCardFields: previous,
              hasLatex: true,
              selectable: false,
              revealCloze: true,
              style: const TextStyle(fontSize: 18),
            ),
          ),
        ),
      );
      return tester.widget<Text>(find.byType(Text).first).textSpan!;
    }

    const front = r'Σ σ \(\gamma x + β + \Sigma\) Γ';
    final question = await face(front, []);
    expect(
      question.toPlainText(includeSemanticsLabels: false),
      'Σ (sigma) σ \uFFFC (gamma, beta) Γ',
    );
    expect(question.toPlainText(), 'Σ σ \uFFFC Γ');
    final maths = tester.widgetList<Math>(find.byType(Math));
    expect(maths, isNotEmpty);
    expect(maths.every((m) => m.parseError == null), isTrue);
    final answer = await face('ς γ Β ϵϑϕϱϖ εθφρπ μνξτχψ', [front]);
    expect(
      answer.toPlainText(includeSemanticsLabels: false),
      'ς γ Β ϵ (epsilon)ϑ (theta)ϕ (fai)ϱ (rho)ϖ (pi) εθφρπ μ (myoo)ν (noo)ξ (ksai)τ (taw)χ (kai)ψ (sai)',
    );
    expect(
      (await face('Plain text', [])).toPlainText(includeSemanticsLabels: false),
      'Plain text',
    );
    expect(
      (await face('γ', null)).toPlainText(includeSemanticsLabels: false),
      'γ',
    );
    expect(
      (await face('γ', [])).toPlainText(includeSemanticsLabels: false),
      'γ (gamma)',
    );
  });
}
