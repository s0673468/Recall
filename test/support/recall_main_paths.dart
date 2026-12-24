import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:health_anki_flutter/app/recall_app.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/decks_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/read_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/stats_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/memory_chart.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_text.dart';

import 'recall_acceptance_fixture.dart';
import 'study_page.dart';

// One procedure shared by the VM gate and the Android main-path run.
// Error-injection scenarios stay in the unit suite, outside the normal path recipe.
Future<void> exerciseRecallMainPaths(WidgetTester tester) async {
  const phoneSize = Size(411, 914);
  final fixedNow = DateTime.utc(2026, 8, 23, 12);

  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  tester.view.physicalSize = phoneSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final dependencies = await createSanitizedAcceptanceDependencies(
    scenario: AcceptanceScenario.rich,
    now: fixedNow,
  );
  final api = dependencies.api as SanitizedRecallApi;

  await tester.pumpWidget(RecallApp(dependencies: dependencies));
  debugDefaultTargetPlatformOverride = null;
  await tester.pumpAndSettle();

  expect(find.byKey(const ValueKey('recall_shell')), findsOneWidget);
  expect(find.byType(CardQuestion), findsOneWidget);
  expect(find.byKey(const ValueKey('study_catch_up_offer')), findsNothing);
  expect(find.text('Large due backlog'), findsNothing);

  await tester.tap(find.text('Show answer'));
  await tester.pumpAndSettle();
  for (final word in ['Again', 'Hard', 'Good', 'Easy']) {
    expect(studyKey(word).hitTestable(), findsOneWidget);
  }

  await openFlagSheet(tester);
  expect(find.text('What’s wrong with this card?'), findsOneWidget);
  await tester.tap(sheetLine('It’s confusing'));
  await tester.pumpAndSettle();
  expect(find.text('Flagged for the weekly review'), findsOneWidget);
  expect(api.appliedFlags.single['reason'], 'confusing');
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();

  await tester.tap(find.text('Good'));
  await tester.pumpAndSettle();
  expect(dependencies.reviewController.state.reviewedThisSession, 1);
  // A rating that has been sent stays sent, and no count of the day shows.
  expect(find.text('Undo'), findsNothing);
  expect(
    find.descendant(
      of: find.byType(StudyScreen, skipOffstage: false),
      matching: studyCount,
      skipOffstage: false,
    ),
    findsNothing,
  );
  await dependencies.reviewController.undo();
  expect(dependencies.reviewController.state.reviewedThisSession, 1);
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();

  await tester.tap(await findInStudyMenu(tester, 'Choose a deck'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const Key('recall_deck_search')),
    'Portuguese',
  );
  await tester.pumpAndSettle();
  // One deck fits the word, and it is one he has to pick himself.
  expect(find.text('Only when you pick them'), findsOneWidget);
  expect(
    find.descendant(
      of: find.byType(DecksScreen),
      matching: find.widgetWithText(InkWell, 'Portuguese'),
    ),
    findsOneWidget,
  );
  await tester.tap(find.byKey(const Key('recall_page_back')));
  await tester.pumpAndSettle();
  expect(find.byType(DecksScreen), findsNothing);

  await tester.tap(placeWord('Stats'));
  await tester.pumpAndSettle();
  expect(find.text('of 100 cards came back'), findsOneWidget);
  expect(find.byType(MemoryChart), findsOneWidget);
  await tester.scrollUntilVisible(
    find.text('Worth reading again'),
    300,
    scrollable: find
        .descendant(
          of: find.byType(StatsScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  expect(find.text('Worth reading again'), findsOneWidget);

  await tester.tap(placeWord('Read'));
  await tester.pumpAndSettle();
  final search = find.byKey(const Key('recall_primer_search'));
  expect(search, findsOneWidget);
  final reading = find
      .descendant(
        of: find.byType(ReadScreen),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      )
      .first;
  await tester.scrollUntilVisible(
    find.text('Contents'),
    200,
    scrollable: reading,
  );
  await tester.scrollUntilVisible(search, -200, scrollable: reading);
  await tester.enterText(search, 'concept 72');
  await tester.pumpAndSettle();
  expect(
    find.descendant(
      of: find.byType(ReadScreen),
      matching: find.byKey(const ValueKey('recall_primer_row_concept-72')),
    ),
    findsOneWidget,
  );

  await tester.tap(placeWord('Study'));
  await tester.pumpAndSettle();
  await tester.tap(await findInStudyMenu(tester, 'Settings'));
  await tester.pumpAndSettle();
  expect(find.text('Remember'), findsOneWidget);
  expect(find.text('of 100 cards'), findsOneWidget);
  expect(find.text('New cards a day'), findsOneWidget);
  expect(find.text('Remind me to study'), findsOneWidget);
  final settingsScroll = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  for (final line in ['New cards by deck', 'Sign out']) {
    await tester.scrollUntilVisible(
      find.text(line),
      300,
      scrollable: settingsScroll,
    );
    expect(find.text(line), findsOneWidget);
  }
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox.shrink());
  dependencies.dispose();
  await tester.pump();
}
