import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_hit.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_text.dart';
import 'package:health_anki_flutter/navigation/recall_page_route.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

/// Android's back gesture, as the system reports it.
Future<void> _back(WidgetTester tester, String call, [double? progress]) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(
          call,
          progress == null
              ? null
              : {
                  'touchOffset': [5.0, 300.0],
                  'progress': progress,
                  'swipeEdge': 0,
                },
        ),
      ),
      (_) {},
    );

void main() {
  group('a page laid over another one', () {
    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  buildRecallPageRoute<void>(
                    nativeIos: false,
                    builder: (_) => const Scaffold(
                      body: Align(
                        alignment: Alignment.topLeft,
                        child: Text('Laid'),
                      ),
                    ),
                  ),
                ),
                child: const Text('Below'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Below'));
      await tester.pumpAndSettle();
    }

    double left(WidgetTester tester) => tester.getTopLeft(find.text('Laid')).dx;

    testWidgets('follows the thumb back and stays when he lets it', (
      tester,
    ) async {
      await open(tester);
      expect(left(tester), 0);
      await _back(tester, 'startBackGesture', 0);
      await _back(tester, 'updateBackGestureProgress', .4);
      await tester.pump();
      final pulled = left(tester);
      expect(pulled, greaterThan(40));

      await _back(tester, 'cancelBackGesture');
      await tester.pump();
      // From where the thumb left it, with no jump.
      expect(left(tester), closeTo(pulled, 1));
      await tester.pumpAndSettle();
      expect(left(tester), 0);
    });

    testWidgets('leaves from where the thumb let go', (tester) async {
      await open(tester);
      await _back(tester, 'startBackGesture', 0);
      await _back(tester, 'updateBackGestureProgress', .5);
      await tester.pump();
      final pulled = left(tester);
      await _back(tester, 'commitBackGesture');
      await tester.pump();
      expect(left(tester), closeTo(pulled, 1));
      var last = left(tester);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        expect(left(tester), greaterThanOrEqualTo(last));
        last = left(tester);
      }
      await tester.pumpAndSettle();
      expect(find.text('Laid'), findsNothing);
      expect(find.text('Below'), findsOneWidget);
    });
  });

  group('the word he looked for', () {
    test('stands out in words only', () {
      expect(
        markWord(
          r'A <b class="so">soft</b> \(softmax\) Softmax &soft;',
          'soft',
        ),
        r'A <b class="so"><b>soft</b></b> \(softmax\) <b>Soft</b>max &soft;',
      );
      expect(markWord('Plain', ' '), 'Plain');
      expect(markWord('Is 1 + 1 = 2?', '1 + 1'), 'Is <b>1 + 1</b> = 2?');
    });
  });

  group('a question with a formula', () {
    setUpAll(loadStudyFonts);

    testWidgets('doesn’t end on one word', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Material(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 344,
                child: CardQuestion(
                  card: testCard(
                    id: 1,
                    front:
                        r'What is the gradient of '
                        r'\(\tfrac12 \lVert Xw - y \rVert^2\) with respect to '
                        r'\(w\)?',
                    back: '',
                    hasLatex: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final words = find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText().startsWith('What is the gradient'),
      );
      // Narrower than the page, so the last line has company.
      expect(tester.getSize(words.first).width, lessThan(330));
      expect(tester.takeException(), isNull);
    });
  });
}
