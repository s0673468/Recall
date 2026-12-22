import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/core/widgets/book/running_head.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';
import 'package:health_anki_flutter/navigation/app_shell.dart';
import 'package:health_anki_flutter/navigation/recall_deep_links.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_acceptance_fixture.dart';
import 'support/study_page.dart';

class _NoLinks implements RecallLinkSource {
  @override
  Future<Uri?> getInitialLink() async => null;

  @override
  Stream<Uri> get links => const Stream.empty();
}

void main() {
  setUpAll(loadStudyFonts);

  Future<ReviewController> pumpShell(
    WidgetTester tester, {
    required Size size,
    bool isWeb = true,
    bool nativeAndroid = false,
    bool nativeIos = false,
    double textScale = 1,
    bool relatedReading = false,
    bool scheduledCard = false,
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
      clock: () => now,
    );
    addTearDown(() {
      controller.dispose();
      prefs.dispose();
      api.disposeFixture();
    });
    await controller.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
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
    await tester.tap(
      find
          .descendant(of: find.byType(RunningHead), matching: find.text(label))
          .hitTestable(),
    );
    await tester.pumpAndSettle();
  }

  final search = find.byKey(const Key('recall_primer_search'));

  testWidgets('each place opens Settings at 320 dp with 2x text', (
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

    for (final place in ['Read', 'Stats', 'Study']) {
      await select(tester, place);
      final more = find.byTooltip('More options').hitTestable();
      expect(more, findsOneWidget, reason: place);
      expect(tester.getSize(more).shortestSide, greaterThanOrEqualTo(48));
      expect(
        tester
            .getSemantics(more)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      await tester.tap(more);
      await tester.pumpAndSettle();
      final settings = sheetLine('Settings');
      await tester.ensureVisible(settings);
      await tester.pumpAndSettle();
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      await tester.tap(find.byKey(const Key('recall_page_back')));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsNothing);
      expect(more, findsOneWidget, reason: place);
      expect(tester.takeException(), isNull, reason: place);
    }
  });

  testWidgets('every place is a full-size target, and one is current', (
    tester,
  ) async {
    for (final (size, scale) in const [
      (Size(320, 780), 1.0),
      (Size(320, 780), 2.0),
      (Size(600, 915), 2.0),
      (Size(1440, 900), 1.0),
    ]) {
      await pumpShell(tester, size: size, textScale: scale);
      for (final place in ['Study', 'Read', 'Stats']) {
        final word = find
            .descendant(
              of: find.byType(RunningHead),
              matching: find.text(place),
            )
            .hitTestable();
        final target = tester.getSemantics(word);
        expect(target.rect.width, greaterThanOrEqualTo(48), reason: place);
        expect(target.rect.height, greaterThanOrEqualTo(48), reason: place);
        final data = target.getSemanticsData();
        expect(data.hasAction(SemanticsAction.tap), isTrue, reason: place);
        expect(
          data.flagsCollection.isSelected,
          place == 'Study' ? Tristate.isTrue : Tristate.isFalse,
          reason: place,
        );
      }
      expect(tester.takeException(), isNull, reason: '$size $scale');
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('a search in Read survives folding, the keyboard and other '
      'places', (tester) async {
    await pumpShell(
      tester,
      size: const Size(933, 704),
      isWeb: false,
      nativeAndroid: true,
      relatedReading: true,
    );
    await select(tester, 'Read');
    await tester.enterText(search, 'Reading beside');
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.resetPadding);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.text('Reading beside Study').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);

    tester.view.viewInsets = FakeViewPadding.zero;
    tester.view.physicalSize = const Size(412, 915);
    await tester.pumpAndSettle();
    await select(tester, 'Stats');
    await select(tester, 'Study');
    tester.view.physicalSize = const Size(933, 704);
    await tester.pumpAndSettle();
    await select(tester, 'Read');
    expect(tester.widget<TextField>(search).controller!.text, 'Reading beside');
    expect(find.text('Reading beside Study').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('resizing keeps the card, its answer and the open explainer', (
    tester,
  ) async {
    final controller = await pumpShell(
      tester,
      size: const Size(1440, 900),
      relatedReading: true,
    );
    final studyElement = tester.element(find.byType(StudyScreen));
    final current = controller.state.current;
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recall_read_explanation')));
    await tester.pumpAndSettle();
    expect(find.text('Reading beside Study'), findsOneWidget);

    void expectSameCard(Size size) {
      expect(
        tester.element(find.byType(StudyScreen, skipOffstage: false)),
        same(studyElement),
        reason: '$size',
      );
      expect(controller.state.current, same(current), reason: '$size');
      expect(controller.state.showBack, isTrue, reason: '$size');
      expect(tester.takeException(), isNull, reason: '$size');
    }

    for (final size in [
      const Size(390, 844),
      const Size(1440, 900),
      for (var width = 320.0; width <= 1440; width += 40) Size(width, 690),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expectSameCard(size);
      expect(studyKey('Good').hitTestable(), findsOneWidget, reason: '$size');
    }
    // The explainer lies over the answer until it is closed.
    expect(find.text('Reading beside Study'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recall_primer_close')));
    await tester.pumpAndSettle();
    expect(find.text('Reading beside Study'), findsNothing);
    expect(
      find.text('The current study session and library state.'),
      findsOneWidget,
    );
    await select(tester, 'Stats');
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await select(tester, 'Study');
    expectSameCard(const Size(390, 844));
    expect(
      find.text('The current study session and library state.'),
      findsOneWidget,
    );
  });

  testWidgets('resume uses the supplied coordinated foreground sync', (
    tester,
  ) async {
    var resumes = 0;
    final controller = await pumpShell(
      tester,
      size: const Size(390, 844),
      scheduledCard: true,
      foregroundSync: () async => resumes++,
    );
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    final current = controller.state.current;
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
    // Coming back never takes the answer away from under his thumb.
    expect(controller.state.current, same(current));
    expect(studyKey('Good').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
