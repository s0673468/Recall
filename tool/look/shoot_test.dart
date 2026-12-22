import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/support/recall_acceptance_fixture.dart';
import 'shooter.dart';

/// The path a study session takes, photographed on every shape and by day and
/// night. Test names are the filters `tool/look/shoot` runs side by side.
void main() {
  setUpAll(loadLookFonts);

  for (final light in [Brightness.light, Brightness.dark]) {
    final time = light == Brightness.light ? 'day' : 'night';
    for (final device in [cover, inner, innerTall, laptop]) {
      testWidgets('study $time ${device.name}.', (tester) async {
        final look = Look(tester, device, prefix: '$time-');
        await look.open(brightness: light);
        await look.shot('01-question');
        await look.tap('Show answer');
        await look.shot('02-answer');
        await look.tap(find.byKey(const Key('recall_read_explanation')));
        await look.shot('03-explainer');
        final scroll = find.descendant(
          of: find.byKey(
            const PageStorageKey('recall_primer_scroll_temperature'),
          ),
          matching: find.byType(Scrollable),
        );
        await tester.drag(
          scroll.evaluate().isEmpty
              ? find.byType(Scrollable).last
              : scroll.first,
          const Offset(0, -620),
        );
        await look.settle();
        await look.shot('04-explainer-lower');
        await tester.drag(
          scroll.evaluate().isEmpty
              ? find.byType(Scrollable).last
              : scroll.first,
          const Offset(0, -6000),
        );
        await look.settle();
        await look.shot('05-explainer-end');
        final back = find.byKey(const Key('recall_primer_back'));
        await look.tap(
          back.evaluate().isEmpty
              ? find.byKey(const Key('recall_primer_close'))
              : back,
        );
        await look.tap('Good');
        await look.shot('06-question-long');
        await look.tap('Show answer');
        await look.shot('07-answer-long');
        await look.tap('Good');
        await look.tap('Show answer');
        await look.shot('08-answer-math');
        await look.tap('Again');
        await look.tap('Show answer');
        await look.shot('09-answer-formula');
        for (var i = 0; i < 2; i++) {
          await look.tap('Good');
          await look.tap('Show answer');
        }
        await look.shot('10-answer-code');
        await look.tap(find.byTooltip('More options'));
        await look.shot('11-menu');
        await look.close();
      });

      testWidgets('end $time ${device.name}.', (tester) async {
        final look = Look(tester, device, prefix: '$time-');
        await look.open(due: 2, brightness: light);
        for (var i = 0; i < 40; i++) {
          if (find.text('Show answer').evaluate().isEmpty) break;
          await look.tap('Show answer');
          if (find.text('Good').evaluate().isEmpty) break;
          await look.tap(i == 0 ? 'Again' : 'Good');
        }
        await look.shot('12-end');
        await look.close();
      });
    }
  }

  testWidgets('motion', (tester) async {
    final look = Look(tester, cover, prefix: 'motion-');
    await look.open(brightness: Brightness.light);
    Future<void> frames(String name, int count) async {
      for (var i = 0; i < count; i++) {
        await look.shot('$name-${i.toString().padLeft(2, '0')}');
        await tester.pump(const Duration(milliseconds: 33));
      }
      await look.settle();
    }

    await tester.tap(find.text('Show answer'));
    await tester.pump();
    await frames('reveal', 9);
    await tester.tap(find.text('Good').last);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    await frames('turn', 10);
    await look.close();
  });

  testWidgets('big text', (tester) async {
    final look = Look(tester, cover, prefix: 'big-');
    await look.open(textScale: 2, brightness: Brightness.light);
    await look.shot('01-question');
    await look.tap('Show answer');
    await look.shot('02-answer');
    await look.tap(find.byTooltip('More options'));
    await look.shot('03-menu');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await look.close();
  });

  testWidgets('places', (tester) async {
    final look = Look(tester, cover, prefix: 'places-');
    await look.open(brightness: Brightness.light);
    await look.tap('Read');
    await look.shot('01-read');
    await look.tap('Stats');
    await look.shot('02-stats');
    await look.close();
  });

  testWidgets('states', (tester) async {
    for (final (name, scenario) in const [
      ('empty', AcceptanceScenario.empty),
      ('offline', AcceptanceScenario.offline),
    ]) {
      final look = Look(tester, cover, prefix: 'state-');
      await look.open(scenario: scenario, brightness: Brightness.light);
      await look.shot(name);
      await look.close();
    }
  });

  testWidgets('short', (tester) async {
    final look = Look(tester, lying, prefix: 'short-');
    await look.open(brightness: Brightness.light);
    await look.shot('01-question');
    await look.tap('Show answer');
    await look.shot('02-answer');
    await look.close();
  });

  testWidgets('undo and notice', (tester) async {
    final look = Look(tester, cover, prefix: 'undo-');
    await look.open(brightness: Brightness.light);
    await look.tap('Show answer');
    await look.tap('Good');
    await look.shot('01-can-undo');
    await look.tap('Undo');
    await look.shot('02-undone');
    await look.tap(find.byTooltip('More options'));
    await look.tap('Something’s wrong with it');
    await look.shot('03-flag');
    await tester.tap(find.text('It’s confusing'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 80));
    }
    await look.shot('04-flagged');
    await look.close();
  });
}
