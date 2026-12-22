import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/support/recall_acceptance_fixture.dart';
import 'shooter.dart';

void main() {
  setUpAll(loadLookFonts);

  for (final device in [cover, inner, laptop]) {
    testWidgets('before ${device.name}', (tester) async {
      final look = Look(tester, device);
      await look.open();
      await look.shot('01-question');
      await look.tap('Show answer');
      await look.shot('02-answer');
      await look.tap('Good');
      await look.shot('03-question-long');
      await look.tap('Show answer');
      await look.shot('04-answer-long');
      await look.tap('Good');
      await look.tap('Show answer');
      await look.shot('05-answer-math');
      await look.tap('Again');
      await look.tap('Show answer');
      await look.shot('06-answer-formula');
      for (var i = 0; i < 2; i++) {
        await look.tap('Good');
        await look.tap('Show answer');
      }
      await look.shot('07-answer-code');
      await look.tap(find.text('Decks'));
      await look.shot('20-decks');
      await look.tap(find.text('Stats'));
      await look.shot('21-stats');
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -700));
      await look.settle();
      await look.shot('22-stats-lower');
      await look.tap(find.text('Read'));
      await look.shot('23-read');
      await look.tap(find.text('Temperature'));
      await look.shot('24-explainer');
      await look.close();
    });

    testWidgets('before end ${device.name}', (tester) async {
      final look = Look(tester, device);
      await look.open(due: 2);
      for (var i = 0; i < 40; i++) {
        if (find.text('Show answer').evaluate().isEmpty) break;
        await look.tap('Show answer');
        if (find.text('Good').evaluate().isEmpty) {
          await look.shot('99-stuck');
          break;
        }
        await look.tap(i == 0 ? 'Again' : 'Good');
      }
      await look.shot('10-end');
      await look.close();
    });
  }

  testWidgets('before settings', (tester) async {
    final look = Look(tester, cover);
    await look.open();
    await look.tap(find.byTooltip('More options'));
    await look.shot('30-menu');
    await look.tap('Settings');
    await look.shot('31-settings');
    await look.close();
  });

  testWidgets('before signed out', (tester) async {
    final look = Look(tester, cover);
    await look.open(scenario: AcceptanceScenario.signedOut);
    await look.shot('40-sign-in');
    await look.close();
  });

  testWidgets('before big text', (tester) async {
    final look = Look(tester, cover);
    await look.open(textScale: 2);
    await look.shot('50-question-200');
    await look.tap('Show answer');
    await look.shot('51-answer-200');
    await look.close();
  });
}
