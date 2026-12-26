import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/core/widgets/book/tailpiece.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';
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

    test('is found with or without its accents', () {
      expect(
        markWord('Ask Schrödinger.', 'schrodinger'),
        'Ask <b>Schrödinger</b>.',
      );
      // The same letter as two characters.
      expect(
        markWord('Ask Schro\u0308dinger.', 'schrödinger'),
        'Ask <b>Schro\u0308dinger</b>.',
      );
      expect(markWord('São  Paulo', 'sao paulo'), '<b>São  Paulo</b>');
    });

    test('is marked word by word when the words stand apart', () {
      expect(
        markWord('Softmax gives a list of probabilities', 'a softmax prob'),
        '<b>Softmax</b> gives a list of <b>prob</b>abilities',
      );
    });

    testWidgets('leaves a formula in the answer whole', (tester) async {
      final card = testCard(
        id: 1,
        front: 'Order',
        back: r'<b>Smaller</b> when \(a<b, c>d\) holds',
        hasLatex: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Material(
            child: CardHit(
              hit: (card: card, deck: '', front: 'Order', match: 'holds'),
              query: 'holds',
              onTap: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widgetList<CardFace>(find.byType(CardFace)).last.html,
        r'Smaller when \(a<b, c>d\) <b>holds</b>',
      );
      expect(tester.takeException(), isNull);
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

  group('a paragraph of an explainer', () {
    Future<String> set(WidgetTester tester, String html) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Material(
            child: CardFace(
              html: html,
              hasLatex: html.contains(r'\('),
              revealCloze: true,
              prose: true,
              style: const TextStyle(fontSize: 18, height: 1.5),
            ),
          ),
        ),
      );
      return tester
          .widget<SelectableText>(find.byType(SelectableText).first)
          .textSpan!
          .toPlainText(includePlaceholders: false);
    }

    testWidgets('keeps its last words together', (tester) async {
      expect(
        await set(tester, 'Divide every score by the temperature.'),
        'Divide every score by the\u00A0temperature.',
      );
      expect(
        await set(tester, 'Both of them are now of the same size.'),
        'Both of them are now of the same\u00A0size.',
      );
    });

    testWidgets('leaves very long last words free to break', (tester) async {
      const long = 'This is electroencephalographically uncharacteristically.';
      expect(await set(tester, long), long);
      expect(await set(tester, 'One'), 'One');
    });
  });

  group('the drawing that closes a day', () {
    final day = DateTime.utc(2026, 12, 25);

    Future<ScrollController> show(
      WidgetTester tester, {
      double above = 0,
      bool still = false,
    }) async {
      Tailpiece.resetForTest();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: CustomScrollView(
              controller: scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverList.list(
                  children: [
                    Center(child: Tailpiece(day: day, size: 300)),
                    SizedBox(height: above),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return scroll;
    }

    Pendulums swing(WidgetTester tester) =>
        tester.state<TailpieceState>(find.byType(Tailpiece)).swing;

    testWidgets('starts again from where he lets the pen go', (tester) async {
      await show(tester);
      final before = swing(tester);
      final middle = tester.getCenter(find.byType(Tailpiece));
      // Straight down, the way a page scrolls.
      final finger = await tester.startGesture(middle);
      for (var i = 0; i < 10; i++) {
        await finger.moveBy(const Offset(0, 9));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getCenter(find.byType(Tailpiece)), middle);
      await finger.up();
      await tester.pump();
      expect(swing(tester), isNot(before));
      expect(
        (swing(tester).at(0) - const Offset(0, .6)).distance,
        lessThan(.02),
      );
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap leaves it alone', (tester) async {
      await show(tester);
      final before = swing(tester);
      await tester.tap(find.byType(Tailpiece));
      await tester.pumpAndSettle();
      expect(swing(tester), before);
    });

    testWidgets('lets a longer page scroll', (tester) async {
      final scroll = await show(tester, above: 2000);
      final before = swing(tester);
      await tester.drag(find.byType(Tailpiece), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(50));
      expect(swing(tester), before);
    });

    testWidgets('is simply there when he wants less motion', (tester) async {
      await show(tester, still: true);
      final before = swing(tester);
      await tester.drag(find.byType(Tailpiece), const Offset(80, 0));
      await tester.pump();
      expect(swing(tester), isNot(before));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });
}
