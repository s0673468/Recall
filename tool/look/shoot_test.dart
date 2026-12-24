import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/memory_chart.dart';
import 'package:health_anki_flutter/core/widgets/book/tailpiece.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:house_style/house_style.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../test/support/recall_acceptance_fixture.dart';
import 'shooter.dart';

/// The path a study session takes, photographed on every shape. Test names are the filters `tool/look/shoot` runs side by side.
void main() {
  setUpAll(loadLookFonts);

  {
    const time = 'night';
    for (final device in [cover, inner, innerTall, laptop]) {
      testWidgets('study $time ${device.name}.', (tester) async {
        final look = Look(tester, device, prefix: '$time-');
        await look.open();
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
        await look.toEnd(
          of: scroll.evaluate().isEmpty
              ? find.byType(Scrollable).last
              : scroll.first,
        );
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
        for (final name in const ['cloze', 'bits']) {
          await look.tap('Good');
          if (name == 'cloze') await look.tap('Show answer');
          if (name == 'cloze') await look.tap('Good');
          await look.shot('10-$name-question');
          await look.tap('Show answer');
          await look.shot('10-$name-answer');
        }
        await look.tap(find.byTooltip('More options'));
        await look.shot('11-menu');
        await look.close();
      });

      testWidgets('end $time ${device.name}.', (tester) async {
        final look = Look(tester, device, prefix: '$time-');
        await look.open(due: 2);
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

  for (final device in [cover, inner]) {
    testWidgets('film ${device.name}.', (tester) async {
      final look = Look(tester, device, prefix: 'film-');
      final film = <String>['ffconcat version 1.0'];
      var frame = 0;
      await look.open(due: 3, opening: true);

      Future<void> hold(double seconds) async {
        final name = 'f${(frame++).toString().padLeft(4, '0')}';
        await look.shot(name);
        film.add("file 'film-$name-${device.name}.png'\nduration $seconds");
      }

      Future<void> move(int frames, {required double then}) async {
        for (var i = 0; i < frames; i++) {
          await hold(1 / 60);
          await tester.pump(const Duration(microseconds: 16667));
        }
        await look.settle();
        await hold(then);
      }

      Future<void> press(Object target, {double then = 1.2}) async {
        await tester.tap(
          target is Finder ? target : find.text(target as String).last,
          warnIfMissed: false,
        );
        await look.load();
        // The line on Stats takes longest to draw.
        await move(target == 'Stats' ? 44 : 22, then: then);
      }

      await hold(.6);
      await move(32, then: .9);
      await press('Show answer', then: 1.1);
      await press('Good', then: .7);
      await press('Show answer', then: .8);
      await press('Again', then: .7);
      await press('Show answer', then: .5);
      await press(find.byKey(const Key('recall_read_explanation')), then: 1.2);
      final close = find.byKey(const Key('recall_primer_close'));
      await press(
        close.evaluate().isEmpty
            ? find.byKey(const Key('recall_primer_back'))
            : close,
        then: .4,
      );
      await press('Good', then: .6);
      await press('Undo', then: .6);
      await press('Stats', then: 1);
      look.write('film-${device.name}.txt', '${film.join('\n')}\n');
      await look.close();
    });
  }

  testWidgets('drawings', (tester) async {
    // Thirty days of drawings on one sheet.
    tester.view.physicalSize = const Size(1500, 1250);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sheet = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: sheet,
          child: ColoredBox(
            color: RecallPalette.night.page,
            child: Wrap(
              children: [
                for (var day = 0; day < 30; day++)
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: Tailpiece(
                      day: DateTime.utc(2026, 12, 24 + day, 3),
                      size: 208,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 4));
    await savePicture(tester, sheet, 'drawings');
  });

  testWidgets('ending', (tester) async {
    final look = Look(tester, cover, prefix: 'ending-');
    Tailpiece.resetForTest();
    await look.open(due: 1);
    await look.tap('Show answer');
    await tester.tap(find.text('Good'));
    await look.load();
    for (var i = 0; i < 40; i++) {
      await look.shot('f${i.toString().padLeft(3, '0')}');
      await tester.pump(const Duration(milliseconds: 100));
    }
    await look.close();
  });

  testWidgets('big text', (tester) async {
    final look = Look(tester, cover, prefix: 'big-');
    await look.open(textScale: 2);
    await look.shot('01-question');
    await look.tap('Show answer');
    await look.shot('02-answer');
    await look.tap(find.byTooltip('More options'));
    await look.shot('03-menu');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await look.close();
  });

  {
    const time = 'night';
    for (final (device, scale) in const [
      (cover, 1.0),
      (cover, 2.0),
      (inner, 1.0),
      (inner, 2.0),
      (innerTall, 1.0),
      (innerTall, 2.0),
      (lying, 1.0),
      (laptop, 1.0),
    ]) {
      final size = scale == 1 ? '' : ' big';
      testWidgets('pages $time ${device.name}$size.', (tester) async {
        final look = Look(
          tester,
          device,
          prefix: 'pages-$time-${scale == 1 ? '' : 'big-'}',
        );
        await look.open(textScale: scale);
        // He missed one today, so there is something to reread.
        await look.tap('Show answer');
        await look.tap('Again');
        await look.tap('Read');
        await look.shot('01-read');
        final chapter = find.byKey(
          const ValueKey('recall_chapter_Language models'),
          skipOffstage: false,
        );
        await tester.scrollUntilVisible(
          chapter,
          300,
          scrollable: find
              .descendant(
                of: find.byKey(const PageStorageKey('recall_read')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await look.settle();
        await look.tap(chapter);
        await look.shot('02-chapter');
        await look.toTop();
        await tester.enterText(
          find.byKey(const Key('recall_primer_search')),
          'temp',
        );
        await look.settle();
        await look.shot('03-search');
        await look.tap(find.byTooltip('Clear'));
        FocusManager.instance.primaryFocus?.unfocus();
        await look.tap('Stats');
        await look.shot('04-stats');
        final line = await tester.startGesture(
          tester.getCenter(find.byType(MemoryChart)),
        );
        await look.settle();
        await look.shot('04b-stats-touched');
        await line.up();
        await look.settle();
        await look.tap(find.byTooltip('Settings').hitTestable());
        await look.shot('05-settings');
        await look.tap(find.byKey(const Key('recall_page_back')));
        await look.tap('Study');
        await look.tap(find.byTooltip('More options').hitTestable());
        await look.tap('Choose a deck');
        await look.shot('06-decks');
        await look.close();
      });

      testWidgets('cover $time ${device.name}$size.', (tester) async {
        final look = Look(
          tester,
          device,
          prefix: 'pages-$time-${scale == 1 ? '' : 'big-'}',
        );
        await look.open(
          scenario: AcceptanceScenario.signedOut,
          textScale: scale,
        );
        await look.shot('07-sign-in');
        await look.tap('Sign in');
        await look.shot('08-sign-in-empty');
        await look.close();
      });
    }
  }

  testWidgets('states', (tester) async {
    for (final (name, scenario) in const [
      ('empty', AcceptanceScenario.empty),
      ('offline', AcceptanceScenario.offline),
    ]) {
      final look = Look(tester, cover, prefix: 'state-');
      await look.open(scenario: scenario);
      await look.shot(name);
      await look.close();
    }
  });

  testWidgets('needs you', (tester) async {
    final look = Look(tester, cover, prefix: 'needs-');
    await look.open();
    (look.deps.api as SanitizedRecallApi).refusal = const PostgrestException(
      message: 'invented refusal',
      code: '23514',
    );
    await look.tap('Show answer');
    await look.tap('Good');
    await tester.pump(const Duration(seconds: 61));
    await look.settle();
    await look.tap('Show answer');
    await look.shot('01-dot');
    await tester.tap(find.byType(HouseName).hitTestable());
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    await look.shot('02-said');
    await look.close();
  });

  testWidgets('short', (tester) async {
    final look = Look(tester, lying, prefix: 'short-');
    await look.open();
    await look.shot('01-question');
    await look.tap('Show answer');
    await look.shot('02-answer');
    await look.tap(find.byTooltip('More options'));
    await look.shot('03-menu');
    await look.close();
  });

  testWidgets('undo and notice', (tester) async {
    final look = Look(tester, cover, prefix: 'undo-');
    await look.open();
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

  {
    const time = 'night';
    testWidgets('corners $time', (tester) async {
      final look = Look(tester, cover, prefix: 'corners-$time-');
      await look.open();
      await look.tap(find.byTooltip('More options').hitTestable());
      await look.shot('01-menu');
      await look.tap('Settings');
      await look.tap('New cards by deck');
      await look.tap('How your schedule works');
      final list = find.byType(Scrollable).hitTestable();
      await tester.drag(list.first, const Offset(0, -2000));
      await look.settle();
      await look.tap('ML');
      await look.shot('02-settings-open');
      await look.tap('How your schedule works');
      await tester.drag(list.first, const Offset(0, -2000));
      await look.settle();
      await look.shot('02b-schedule');
      await look.tap('Sign out');
      await look.shot('03-sign-out');
      await look.tap('Stay signed in');
      await look.tap(find.byKey(const Key('recall_page_back')));
      await look.tap('Read');
      await tester.enterText(
        find.byKey(const Key('recall_primer_search')),
        'temp',
      );
      await look.settle();
      await look.tap(find.textContaining('Temperature: you raise'));
      await look.shot('04-card');
      await look.tap(find.byKey(const Key('recall_page_back')));
      await look.tap('Temperature');
      await look.shot('05-explainer-from-read');
      await tester.drag(
        find.byType(Scrollable).hitTestable().first,
        const Offset(0, -9000),
      );
      await look.settle();
      await look.shot('06-try-it');
      await look.tap('Show answer');
      await look.shot('08-try-answer');
      await look.close();
    });
  }
}
