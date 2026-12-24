import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';
import 'package:health_anki_flutter/features/settings/presentation/widgets/time_sheet.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/recall_acceptance_fixture.dart' show AcceptanceReminderPlatform;
import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

/// The time of the study reminder, on two wheels.
void main() {
  // Real letters: only they show whether a digit fits.
  setUpAll(loadStudyFonts);

  for (final (name, size) in [
    ('closed', const Size(388, 900)),
    ('narrow', const Size(320, 640)),
    ('unfolded', const Size(884, 790)),
    ('lying', const Size(900, 388)),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final all24 in [false, true]) {
        testWidgets('every word on it is whole: $name, ${scale}x, '
            '${all24 ? '24 hours' : 'AM and PM'}', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          TimeOfDay? chosen;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildRecallTheme(RecallPalette.night),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  alwaysUse24HourFormat: all24,
                ),
                child: child!,
              ),
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () async => chosen = await showTimeSheet(
                    context,
                    title: 'Remind me every day at',
                    // Not on the five-minute steps, and kept all the same.
                    initial: const TimeOfDay(hour: 20, minute: 48),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          for (final word in [all24 ? '20' : '8 PM', '48', 'Set']) {
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.text(word),
                matching: find.byType(RichText),
              ),
            );
            expect(paragraph.didExceedMaxLines, isFalse, reason: word);
            expect(
              paragraph.getMaxIntrinsicWidth(double.infinity),
              lessThanOrEqualTo(paragraph.size.width + .5),
              reason: '$word has its width',
            );
          }

          // One step down the drum is one step on the clock.
          await tester.ensureVisible(find.text(all24 ? '21' : '9 PM'));
          await tester.tap(find.text(all24 ? '21' : '9 PM'));
          await tester.pumpAndSettle();
          final set = find.byKey(const Key('recall_time_set'));
          await tester.ensureVisible(set);
          await tester.pumpAndSettle();
          await tester.tap(set);
          await tester.pumpAndSettle();
          expect(chosen, const TimeOfDay(hour: 21, minute: 48));
        });
      }
    }
  }

  testWidgets('closing the sheet without Set chooses nothing', (tester) async {
    var closed = false;
    TimeOfDay? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              chosen = await showTimeSheet(
                context,
                title: 'Remind me every day at',
                initial: const TimeOfDay(hour: 20, minute: 48),
              );
              closed = true;
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('21'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(chosen, isNull);
  });

  testWidgets('a tap turns the wheel with motion turned off', (tester) async {
    TimeOfDay? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: true, alwaysUse24HourFormat: true),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => chosen = await showTimeSheet(
              context,
              title: 'Remind me every day at',
              initial: const TimeOfDay(hour: 20, minute: 48),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('21'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recall_time_set')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(chosen, const TimeOfDay(hour: 21, minute: 48));
  });

  for (final (all24, words) in [
    (true, 'Every day at 19:00'),
    (false, 'Every day at 7:00 PM'),
  ]) {
    testWidgets('Settings writes the time like the clock: $words', (
      tester,
    ) async {
      const owner = 'synthetic-owner';
      SharedPreferences.setMockInitialValues({
        'recall_study_reminder_enabled:$owner': true,
      });
      final api = FakeRecallApi([])..user = testUser(owner);
      final prefs = RecallPrefsController(api: api);
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        prefs: prefs,
      );
      final reminder = StudyReminderController(
        platform: AcceptanceReminderPlatform(),
      );
      addTearDown(reminder.dispose);
      addTearDown(prefs.dispose);
      addTearDown(controller.dispose);
      await prefs.activateOwner(owner);
      await reminder.activateOwner(owner);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: all24),
            child: child!,
          ),
          home: SettingsScreen(
            ownerId: owner,
            prefs: prefs,
            controller: controller,
            reminder: reminder,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(words), findsOneWidget);
    });
  }
}
