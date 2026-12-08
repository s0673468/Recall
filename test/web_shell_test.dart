import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/rating_bar.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';
import 'package:health_anki_flutter/navigation/app_shell.dart';
import 'package:health_anki_flutter/navigation/recall_deep_links.dart';

import 'support/recall_acceptance_fixture.dart';

class _NoLinks implements RecallLinkSource {
  @override
  Future<Uri?> getInitialLink() async => null;

  @override
  Stream<Uri> get links => const Stream.empty();
}

void main() {
  Future<ReviewController> pumpShell(
    WidgetTester tester, {
    required Size size,
    bool isWeb = true,
    bool nativeAndroid = false,
    bool nativeIos = false,
    double textScale = 1,
    bool relatedReading = false,
    bool scheduledCard = false,
    DateTime Function()? clock,
    Future<void> Function()? foregroundSync,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.utc(2026, 10, 5, 12);
    final api = SanitizedRecallApi(
      scenario: AcceptanceScenario.rich,
      dataset: SanitizedRecallDataset(
        now: now,
        decks: const [DeckRow(deckId: 1, name: 'ML::Browser parity')],
        cards: [
          ReviewCard(
            id: 1,
            guid: 'web-shell-sanitized-card',
            deckId: 1,
            front: 'What survives a browser resize?',
            back: 'The current study session and library state.',
            hasLatex: false,
            tags: relatedReading ? 'node::rotation' : null,
            stability: scheduledCard ? 17 : null,
            difficulty: scheduledCard ? 8.2 : null,
            due: scheduledCard ? now : null,
            state: scheduledCard ? 2 : 0,
            reps: 0,
            lapses: 0,
            lastReview: scheduledCard
                ? now.subtract(const Duration(days: 13))
                : null,
          ),
        ],
        reviews: const [],
        noteTags: relatedReading
            ? const {'web-shell-sanitized-card': 'node::rotation'}
            : const {},
        conceptNodes: const [],
        conceptPages: relatedReading
            ? [
                ConceptPage(
                  nodeId: 'rotation',
                  title: 'Reading beside Study',
                  bodyHtml: List.generate(
                    40,
                    (i) => '<p>Reading paragraph $i: a retained position.</p>',
                  ).join(),
                  updatedAt: now,
                ),
              ]
            : const [],
      ),
    );
    final prefs = RecallPrefsController(api: api);
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      clock: clock ?? () => now,
    );
    addTearDown(() {
      controller.dispose();
      prefs.dispose();
      api.disposeFixture();
    });
    await controller.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHouseTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: AppShell(
          controller: controller,
          api: api,
          prefs: prefs,
          linkSource: _NoLinks(),
          isWeb: isWeb,
          nativeAndroid: nativeAndroid,
          nativeIos: nativeIos,
          foregroundSync: foregroundSync,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  Future<void> select(WidgetTester tester, String label) async {
    final chrome = find.byType(
      find.byType(HouseRail).evaluate().isEmpty ? HouseBottomBar : HouseRail,
    );
    await tester.tap(find.descendant(of: chrome, matching: find.text(label)));
    await tester.pumpAndSettle();
  }

  testWidgets('each phone tab opens Settings at 320 dp with 2x text', (
    tester,
  ) async {
    final controller = await pumpShell(
      tester,
      size: const Size(320, 780),
      isWeb: false,
      nativeAndroid: true,
      textScale: 2,
    );
    final prefs = tester.widget<AppShell>(find.byType(AppShell)).prefs;
    await prefs.activateOwner(controller.currentUser!.id);
    await tester.pumpAndSettle();

    for (final tab in ['Study', 'Decks', 'Stats', 'Read']) {
      await select(tester, tab);
      final button = find.widgetWithIcon(IconButton, Icons.settings_outlined);
      expect(button.hitTestable(), findsOneWidget, reason: tab);
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
      final label = find.bySemanticsLabel('Settings');
      expect(label, findsOneWidget, reason: tab);
      expect(
        tester
            .getSemantics(label)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('Memory target'), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(button.hitTestable(), findsOneWidget, reason: tab);
    }
    expect(tester.takeException(), isNull);
  });

  void expectCompanion(
    WidgetTester tester, {
    required bool visible,
    required double minimumReadingWidth,
  }) {
    final reading = find.byKey(const Key('recall_reading_column'));
    final width = reading.evaluate().isEmpty
        ? 0
        : tester.getSize(reading).width;
    expect(
      width,
      visible ? greaterThanOrEqualTo(minimumReadingWidth) : 0,
      reason: 'Reading width at ${tester.view.physicalSize}',
    );
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'reading search survives narrowing the browser and changing tabs',
    (tester) async {
      await pumpShell(tester, size: const Size(1440, 900));
      final search = find.descendant(
        of: find.byKey(const Key('recall_reading_column')),
        matching: find.byKey(const Key('recall_primer_search')),
      );
      await tester.ensureVisible(search);
      await tester.enterText(search, 'Retained reading query');
      await tester.pumpAndSettle();
      await select(tester, 'Stats');
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await select(tester, 'Study');
      expect(
        tester.getSize(find.byKey(const Key('recall_reading_column'))).width,
        0,
      );
      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(search).controller!.text,
        'Retained reading query',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('resizing preserves the active card, reveal and library search', (
    tester,
  ) async {
    final controller = await pumpShell(tester, size: const Size(1440, 900));
    final studyElement = tester.element(find.byType(StudyScreen));
    final current = controller.state.current;
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    expect(controller.state.showBack, isTrue);

    await select(tester, 'Decks');
    await tester.enterText(
      find.byKey(const Key('recall_deck_search')),
      'Browser parity',
    );
    await tester.pumpAndSettle();
    for (final size in [
      const Size(390, 844),
      const Size(900, 900),
      const Size(1440, 900),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(
        tester.element(find.byType(StudyScreen, skipOffstage: false)),
        same(studyElement),
      );
      expect(controller.state.current, same(current));
      expect(controller.state.showBack, isTrue);
      final search = tester.widget<TextField>(
        find.byKey(const Key('recall_deck_search')),
      );
      expect(search.controller!.text, 'Browser parity');
      final rail = find.byType(HouseRail);
      if (size.width >= HsLayout.railFrom) {
        expect(tester.widget<HouseRail>(rail).selectedIndex, 1);
      } else {
        expect(rail, findsNothing);
        expect(
          tester
              .widget<HouseBottomBar>(find.byType(HouseBottomBar))
              .selectedIndex,
          1,
        );
      }
      expect(tester.takeException(), isNull);
    }
    await select(tester, 'Study');
    expect(controller.state.showBack, isTrue);
    expect(
      find.text('The current study session and library state.'),
      findsOneWidget,
    );

    // Main split at 1000 dp inside its 64 dp rail, divider and 24 dp margins.
    for (final width in [
      for (var width = 800.0; width <= 1440; width += 40) width,
      1088.0,
      1089.0,
    ]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
      expectCompanion(tester, visible: width >= 1089, minimumReadingWidth: 466);
      expect(tester.element(find.byType(StudyScreen)), same(studyElement));
      expect(controller.state.current, same(current));
      expect(controller.state.showBack, isTrue);
    }
  });

  testWidgets('rail name fits at 2x without widening the destination rail', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(600, 915), textScale: 2);
    final rail = find.byType(HouseRail);
    final name = find.byKey(const Key('recall_rail_name'));
    expect(rail, findsOneWidget);
    expect(find.byType(HouseBottomBar), findsNothing);
    final widget = tester.widget<Text>(name);
    expect(widget.semanticsLabel, 'Recall');
    expect(widget.style, HsType.section);
    final context = tester.element(name);
    double width(String label, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final result = painter.width;
      painter.dispose();
      return result;
    }

    final railWidget = tester.widget<HouseRail>(rail);
    final maximumLabelWidth = [
      for (final destination in [
        ...railWidget.destinations,
        railWidget.settings!,
      ])
        width(destination.label, HsBar.labelStyle),
    ].reduce((a, b) => a > b ? a : b);
    final forLabels = (maximumLabelWidth + 2 * HsSpace.relatedLines)
        .ceilToDouble();
    expect(
      tester.getSize(rail).width,
      forLabels > HsRail.width ? forLabels : HsRail.width,
    );
    expect(
      width(widget.data!, widget.style!),
      lessThanOrEqualTo(tester.getSize(name).width),
    );
    expect(
      tester.getSize(name).height,
      closeTo(2 * HsType.section.fontSize! * HsType.section.height!, 1),
    );
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(599, 915);
    await tester.pumpAndSettle();
    expect(rail, findsNothing);
    expect(find.byType(HouseBottomBar), findsOneWidget);
  });

  testWidgets('Android companion keeps search across keyboard, fold and tabs', (
    tester,
  ) async {
    final controller = await pumpShell(
      tester,
      size: const Size(800, 690),
      isWeb: false,
      nativeAndroid: true,
      relatedReading: true,
    );
    // Main split at 680 dp of pane space plus its gutter and outer chrome.
    for (final width in [
      786.0,
      787.0,
      for (var width = 800.0; width <= 1440; width += 40) width,
    ]) {
      tester.view.physicalSize = Size(width, 690);
      await tester.pumpAndSettle();
      expectCompanion(tester, visible: width >= 787, minimumReadingWidth: 340);
    }
    tester.view.physicalSize = const Size(933, 704);
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: find.byKey(const Key('recall_reading_column')),
      matching: find.byKey(const Key('recall_primer_search')),
    );
    await tester.enterText(search, 'Reading beside');
    tester.view.padding = const FakeViewPadding(
      top: 24,
      bottom: 24,
      left: 24,
      right: 24,
    );
    addTearDown(tester.view.resetPadding);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const Key('recall_reading_column'))).width,
      greaterThan(340),
    );
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.physicalSize = const Size(412, 915);
    await tester.pumpAndSettle();
    await select(tester, 'Read');
    await select(tester, 'Study');
    tester.view.physicalSize = const Size(933, 704);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, 'Reading beside');
    expect(controller.state.showBack, isFalse);
    expect(controller.state.reviewedThisSession, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('resume uses the supplied coordinated foreground sync', (
    tester,
  ) async {
    var resumes = 0;
    var now = DateTime.utc(2026, 10, 5, 12);
    final controller = await pumpShell(
      tester,
      size: const Size(390, 844),
      scheduledCard: true,
      clock: () => now,
      foregroundSync: () async => resumes++,
    );
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    final ratingBar = find.byType(RatingBar);
    final before = tester.widget<RatingBar>(ratingBar).intervals[Rating.good];
    // The wall clock advances while the widget timer has not run.
    now = now.add(const Duration(days: 30));
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(resumes, 1);
    final after = tester.widget<RatingBar>(ratingBar).intervals[Rating.good];
    expect(after, isNot(before));
    expect(
      after,
      controller.engine
          .review(controller.state.current!, Rating.good, now: now)
          .due
          .difference(now),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
