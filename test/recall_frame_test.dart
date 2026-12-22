import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/core/widgets/frame/app_name.dart';
import 'package:health_anki_flutter/core/widgets/frame/app_places.dart';
import 'package:health_anki_flutter/core/widgets/frame/main_button.dart';
import 'package:health_anki_flutter/features/auth/presentation/recall_sign_in_screen.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

/// What every screen of every app in the family shares: the name and its dot,
/// one main button at one height, and the places as words.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(loadStudyFonts);

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(393, 852),
    bool still = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: still,
            viewPadding: const EdgeInsets.only(top: 36, bottom: 24),
            padding: const EdgeInsets.only(top: 36, bottom: 24),
          ),
          child: child!,
        ),
        home: child,
      ),
    );
    await tester.pump();
  }

  group('the dot', () {
    BoxDecoration dot(WidgetTester tester) =>
        tester
                .widget<DecoratedBox>(
                  find.descendant(
                    of: find.byType(AppName),
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .decoration
            as BoxDecoration;

    testWidgets('stands on the line of the name', (tester) async {
      await show(tester, const Scaffold(body: Center(child: AppName())));
      final text = find.descendant(
        of: find.byType(AppName),
        matching: find.byType(RichText),
      );
      final paragraph = tester.renderObject<RenderBox>(text.first);
      final line =
          tester.getTopLeft(text.first).dy +
          paragraph.getDryBaseline(
            paragraph.constraints,
            TextBaseline.alphabetic,
          )!;
      final box = tester.getRect(
        find.descendant(
          of: find.byType(AppName),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(box.size, const Size(6, 6));
      expect(box.bottom, moreOrLessEquals(line, epsilon: .6));
    });

    testWidgets('is still when all is well, and says only the name', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await show(tester, const Scaffold(body: AppName()));
      await tester.pump(const Duration(seconds: 3));
      expect(tester.hasRunningAnimations, isFalse);
      expect(dot(tester).boxShadow, isEmpty);
      expect(dot(tester).color, RecallPalette.night.accent);
      expect(find.semantics.byLabel('Recall'), findsOne);
      semantics.dispose();
    });

    for (final still in [false, true]) {
      testWidgets(
        'breathes only once a wait lasts${still ? ', and glows without '
                  'moving when motion is off' : ''}',
        (tester) async {
          final semantics = tester.ensureSemantics();
          const name = Scaffold(body: AppName(pulse: AppPulse.working));
          await show(tester, name, still: still);
          await tester.pump(const Duration(milliseconds: 300));
          expect(dot(tester).boxShadow, isEmpty);
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump(const Duration(milliseconds: 700));
          expect(dot(tester).boxShadow, isNotEmpty);
          expect(tester.hasRunningAnimations, !still);
          expect(find.semantics.byLabel('Recall, working'), findsOne);
          await show(tester, const Scaffold(body: AppName()), still: still);
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump();
          expect(dot(tester).boxShadow, isEmpty);
          expect(tester.hasRunningAnimations, isFalse);
          semantics.dispose();
        },
      );
    }
  });

  group('the main button', () {
    final page = ConceptPage(
      nodeId: 'invented',
      title: 'Invented page',
      bodyHtml: 'Short.',
      updatedAt: DateTime.utc(2026, 12, 1),
    );

    for (final size in const [
      Size(320, 693),
      Size(393, 852),
      Size(852, 780),
      Size(1440, 900),
    ]) {
      testWidgets('is in the same place on every screen at '
          '${size.width.toInt()} dp', (tester) async {
        final controller = ReviewController(
          api: FakeRecallApi([testCard(id: 1, front: 'Q', back: 'A')]),
          engine: FsrsEngine(),
          store: LocalReviewStore(),
          clock: () => DateTime.utc(2026, 12, 22, 12),
        );
        addTearDown(controller.dispose);
        await controller.load();
        void inPlace(String word) {
          final key = tester.getRect(studyKey(word));
          expect(key.bottom, size.height - 100, reason: word);
          expect(key.height, 62, reason: word);
          expect(size.width - key.right, greaterThanOrEqualTo(22));
          if (size.width < 680) {
            expect(key.left, 22, reason: word);
            expect(key.right, size.width - 22, reason: word);
          }
        }

        await show(
          tester,
          Scaffold(
            body: AppFrame(
              labels: const ['Study', 'Read', 'Stats'],
              index: 0,
              onSelect: (_) {},
              child: StudyScreen(controller: controller, nativeIos: false),
            ),
          ),
          size: size,
        );
        await tester.pumpAndSettle();
        inPlace('Show answer');
        final strip = tester.getRect(studyKey('Show answer'));
        await tester.tap(studyKey('Show answer'));
        await tester.pumpAndSettle();
        expect(tester.getRect(studyKey('Good')).bottom, strip.bottom);
        expect(tester.getRect(studyKey('Good')).height, strip.height);
        expect(tester.getRect(studyKey('Again')).left, strip.left);
        expect(tester.getRect(studyKey('Easy')).right, strip.right);

        await show(
          tester,
          RecallSignInScreen(controller: controller),
          size: size,
        );
        await tester.pumpAndSettle();
        inPlace('Sign in');

        await show(
          tester,
          PrimerScreen(page: page, conceptNodes: const [], fromCard: true),
          size: size,
        );
        await tester.pumpAndSettle();
        final back = tester.getRect(studyKey('Back to the card'));
        expect(back.bottom, size.height - 100);
        expect(back.height, 62);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  testWidgets('the sand mark moves to the word he picks', (tester) async {
    var index = 0;
    await show(
      tester,
      StatefulBuilder(
        builder: (context, setState) => Scaffold(
          body: AppFrame(
            labels: const ['Study', 'Read', 'Stats'],
            index: index,
            onSelect: (value) => setState(() => index = value),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    final mark = find.descendant(
      of: find.byType(AppPlaces),
      matching: find.byType(AnimatedPositioned),
    );
    double off(String word) =>
        (tester.getCenter(mark).dx - tester.getCenter(find.text(word)).dx)
            .abs();
    expect(off('Study'), lessThan(1));
    await tester.tap(placeWord('Stats'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(off('Study'), greaterThan(1));
    expect(off('Stats'), greaterThan(1));
    await tester.pumpAndSettle();
    expect(off('Stats'), lessThan(1));
    expect(MainAction.height, 62);
  });
}
