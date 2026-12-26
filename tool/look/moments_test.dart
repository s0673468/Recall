import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/core/widgets/book/tailpiece.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_text.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import '../../test/support/recall_acceptance_fixture.dart';
import 'demo_content.dart';
import 'shooter.dart';

/// The smaller moments, one film strip each: a word in search, a card put
/// aside, another deck, a line that drops. Run with
/// `tool/look/shoot OUT tool/look/moments_test.dart`.
void main() {
  setUpAll(loadLookFonts);

  /// Invented questions with a formula somewhere in them.
  const formulas = [
    r'Attention: why divide the scores by \(\sqrt{d_k}\)?',
    r'What does \(\operatorname{Var}(\bar{X}) = \dfrac{\sigma^2}{n}\) say '
        r'about collecting more data?',
    r'You double \(n\). What happens to the standard error '
        r'\(\sigma / \sqrt{n}\)?',
    r'Why does \(\sigma(z)\) learn slowly when \(z\) is large?',
    r'Bayes: what is \(P(A \mid B)\) when \(A\) and \(B\) are independent?',
    r'A layer has weights \(W \in \mathbb{R}^{m \times n}\). How many '
        r'numbers does it learn?',
    r'What is the gradient of \(\tfrac12 \lVert Xw - y \rVert^2\) with '
        r'respect to \(w\)?',
    r'Which \(k\) makes \(\binom{n}{k}\) largest?',
    r'If \(\lambda = 0\), what is left of ridge regression?',
    r'Cross-entropy \(-\sum_i p_i \log q_i\): when is it smallest?',
  ];

  for (final (name, width, scale) in const [
    ('cover', 344.0, 1.0),
    ('narrow', 300.0, 1.0),
    ('inner', 340.0, 1.3),
    ('laptop', 520.0, 1.0),
  ]) {
    testWidgets('formulas $name.', (tester) async {
      tester.view.physicalSize = Size((width + 48) * 5, 1000) * 1.5;
      tester.view.devicePixelRatio = 1.5;
      addTearDown(tester.view.reset);
      final sheet = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(name == 'laptop' ? 1200 : width + 44, 900),
              textScaler: TextScaler.linear(scale),
            ),
            child: RepaintBoundary(
              key: sheet,
              child: Material(
                color: RecallPalette.night.page,
                child: SingleChildScrollView(
                  child: Wrap(
                    children: [
                      for (final (i, front) in formulas.indexed)
                        Container(
                          width: width + 47,
                          height: 480,
                          padding: const EdgeInsets.all(22),
                          alignment: Alignment.topLeft,
                          child: CardQuestion(
                            card: ReviewCard(
                              id: i,
                              guid: 'f$i',
                              deckId: 1,
                              front: front,
                              back: '',
                              hasLatex: true,
                              stability: 6,
                              difficulty: 5,
                              due: null,
                              state: 2,
                              reps: 1,
                              lapses: 0,
                              lastReview: null,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await savePicture(tester, sheet, 'formulas-$name');
    });
  }

  /// Every second picture of what follows.
  Future<void> strip(Look look, String name, {int frames = 16}) async {
    await look.load();
    for (var i = 0; i < frames; i++) {
      await look.shot('$name-${i.toString().padLeft(2, '0')}');
      await look.tester.pump(const Duration(microseconds: 33333));
    }
    await look.settle();
    await look.shot('$name-end');
  }

  Future<void> press(Look look, Object target, String name) async {
    final finder = target is Finder ? target : find.text(target as String);
    await look.tester.tap(finder.first, warnIfMissed: false);
    await strip(look, name);
  }

  for (final device in [cover, inner]) {
    final dots = find.byTooltip('More options').hitTestable();

    testWidgets('turn ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'turn-');
      await look.open();
      await look.tap('Show answer');
      await press(look, 'Good', '1-good');
      await look.tap('Show answer');
      await press(look, 'Again', '2-again');
      await press(look, 'Undo', '3-undo');
      await look.close();
    });

    testWidgets('aside ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'aside-');
      await look.open();
      await look.tap('Show answer');
      await press(look, dots, '1-menu');
      await press(look, 'Something’s wrong with it', '2-why');
      await press(look, 'It’s confusing', '3-flagged');
      await look.tap(dots);
      await look.tap('Something’s wrong with it');
      await press(look, 'Delete it', '4-deleted');
      await look.tap('Show answer');
      await look.tap(dots);
      await press(look, 'Like this card', '5-liked');
      await look.tap(dots);
      await look.shot('6-menu-liked');
      await press(look, 'Hide it until Sunday', '7-hidden');
      await look.close();
    });

    testWidgets('search ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'search-');
      await look.open();
      await look.tap('Read');
      final field = find.byKey(const Key('recall_primer_search'));
      Future<void> type(String words, String name) async {
        await tester.enterText(field, words);
        await look.settle();
        await look.shot(name);
      }

      await tester.tap(field);
      await strip(look, '0-touched', frames: 6);
      await type('model', '1-model');
      await type('softmax', '2-softmax');
      await type('var', '3-formula');
      await type('zebra', '4-nothing');
      await type('temp', '5-temp');
      await press(
        look,
        find.textContaining('you raise', findRichText: true).hitTestable(),
        '6-card',
      );
      await press(look, find.byKey(const Key('recall_page_back')), '7-back');
      await look.close();
    });

    testWidgets('decks ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'decks-');
      final today = DateTime.now();
      final now = DateTime.utc(today.year, today.month, today.day, 21, 40);
      final small = demoLibrary(now: now);
      await look.open(
        library: SanitizedRecallDataset(
          now: small.now,
          decks: [
            ...small.decks,
            for (final (i, name) in const [
              'Statistics::Module 1: Counting',
              'Statistics::Module 2: Chance',
              'Statistics::Module 10: Tests',
              'Deep learning::Attention',
              'Deep learning::Training',
              'Deep learning::Evaluation',
              'History',
              'Opt-in::Chess openings',
            ].indexed)
              DeckRow(deckId: 20 + i, name: name),
          ],
          cards: small.cards,
          reviews: small.reviews,
          noteTags: small.noteTags,
          conceptNodes: small.conceptNodes,
          conceptPages: small.conceptPages,
        ),
      );
      await look.tap(dots);
      await press(look, 'Choose a deck', '1-open');
      await look.toEnd();
      await look.shot('2-lower');
      await look.toTop();
      await tester.enterText(
        find.byKey(const Key('recall_deck_search')),
        'mod',
      );
      await look.settle();
      await look.shot('3-search');
      await tester.enterText(find.byKey(const Key('recall_deck_search')), '');
      await look.settle();
      await press(look, 'Math', '4-chosen');
      await look.tap(dots);
      await look.shot('5-menu');
      await look.tap('Deck: Math');
      await look.shot('6-again');
      await look.close();
    });

    testWidgets('settings ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'settings-');
      await look.open();
      await look.tap('Read');
      await press(look, find.byTooltip('Settings').hitTestable(), '1-open');
      final slider = find.byType(Slider);
      final drag = await tester.startGesture(
        tester.getTopLeft(slider) +
            Offset(tester.getSize(slider).width * .74, 24),
      );
      await drag.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 300));
      await drag.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 300));
      await look.shot('2-dragged');
      await drag.up();
      await look.settle();
      await press(look, find.text('Remind me to study'), '3-reminder');
      final time = find.byKey(const Key('recall_reminder_time'));
      if (time.evaluate().isNotEmpty) {
        await look.tap(time);
        await look.shot('4-time');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await look.settle();
      }
      await look.close();
    });

    testWidgets('offline ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'offline-');
      await look.open();
      (look.deps.api as SanitizedRecallApi).online = false;
      await look.tap('Show answer');
      await look.tap('Good');
      await tester.pump(const Duration(seconds: 61));
      await look.settle();
      await look.shot('1-study');
      await look.tap(dots);
      await look.tap('Refresh');
      await look.shot('2-refreshed');
      await look.tap('Read');
      await look.shot('3-read');
      await look.tap('Stats');
      await look.shot('4-stats');
      await look.close();
    });

    testWidgets('empty ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'empty-');
      await look.open(scenario: AcceptanceScenario.empty);
      await look.shot('1-study');
      await look.tap('Read');
      await look.shot('2-read');
      await look.tap('Stats');
      await look.shot('3-stats');
      await look.tap('Study');
      await look.tap(dots);
      await look.shot('4-menu');
      await look.tap('Choose a deck');
      await look.shot('5-decks');
      await look.close();
    });

    testWidgets('cold offline ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'cold-offline-');
      await look.open(scenario: AcceptanceScenario.offline);
      await look.shot('1-study');
      await look.tap('Read');
      await look.shot('2-read');
      await look.tap('Stats');
      await look.shot('3-stats');
      await look.close();
    });
  }

  testWidgets('pen', (tester) async {
    final look = Look(tester, cover, prefix: 'pen-');
    Tailpiece.resetForTest();
    await look.open(due: 1);
    await look.tap('Show answer');
    await look.tap('Good');
    await tester.pump(const Duration(seconds: 4));
    await look.shot('1-today');
    final middle = tester.getCenter(find.byType(Tailpiece));
    final finger = await tester.startGesture(middle + const Offset(20, 10));
    for (var i = 1; i <= 8; i++) {
      await finger.moveBy(const Offset(9, 7));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await look.shot('2-held');
    await finger.up();
    await look.load();
    for (final (name, wait) in const [('3-drawing', 900), ('4-drawn', 3000)]) {
      await tester.pump(Duration(milliseconds: wait));
      await look.shot(name);
    }
    await look.close();
  });

  testWidgets('words', (tester) async {
    final look = Look(tester, cover, prefix: 'words-');
    await look.open();
    await look.tap('Read');
    final field = find.byKey(const Key('recall_primer_search'));
    for (final (name, words) in const [
      ('1-apart', 'probabilities softmax'),
      ('2-formula', 'attention scores'),
    ]) {
      await tester.enterText(field, words);
      await look.settle();
      await look.shot(name);
    }
    await look.close();
  });
}
