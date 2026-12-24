import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/core/widgets/book/book_page.dart';
import 'package:health_anki_flutter/core/widgets/frame/app_frame.dart';
import 'package:health_anki_flutter/features/auth/presentation/recall_sign_in_screen.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/recall_head.dart';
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
    // How it is drawn is the kit's business; when it says what is Recall's.
    Future<(ReviewController, FakeRecallApi)> name(WidgetTester tester) async {
      final api = FakeRecallApi([testCard(id: 1, front: 'Q', back: 'A')]);
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        clock: () => DateTime.utc(2026, 12, 22, 12),
      );
      addTearDown(controller.dispose);
      await show(
        tester,
        Scaffold(
          body: RecallName(controller: controller, builder: (_, name) => name),
        ),
      );
      return (controller, api);
    }

    HouseDot dot(WidgetTester tester) =>
        tester.widget<HouseName>(find.byType(HouseName)).dot;

    testWidgets('breathes only once a wait lasts', (tester) async {
      final (controller, api) = await name(tester);
      await controller.load();
      await tester.pump(const Duration(seconds: 1));
      expect(dot(tester), HouseDot.still);

      final held = Completer<void>();
      api.beforeQueue = () => held.future;
      final load = controller.load();
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.state.loading, isTrue);
      expect(dot(tester), HouseDot.still);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(dot(tester), HouseDot.working);
      held.complete();
      await load;
      await tester.pump();
      expect(dot(tester), HouseDot.still);
    });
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
            body: inFrame(
              controller,
              StudyScreen(controller: controller, nativeIos: false),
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

  group('the ring round what the keyboard is on', () {
    Rect? ring(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.foregroundPainter)
        .whereType<KeyboardFocusPainter>()
        .single
        .rect;

    /// A page only listens for keys. A ring round all of it would say nothing.
    Future<void> check(WidgetTester tester, Widget page) async {
      await show(tester, KeyboardFocusOutline(child: page));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(ring(tester), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(ring(tester)!.height, lessThan(80));
      await tester.pumpWidget(const SizedBox());
    }

    testWidgets('is not drawn round Study', (tester) async {
      final controller = ReviewController(
        api: FakeRecallApi([testCard()]),
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await check(
        tester,
        Scaffold(
          body: inFrame(
            controller,
            StudyScreen(controller: controller, nativeIos: false),
          ),
        ),
      );
    });

    testWidgets('is not drawn round a page on top', (tester) async {
      await check(
        tester,
        BookLeaf(
          title: 'Settings',
          child: BookEntry(title: 'Keys', onTap: () {}),
        ),
      );
    });
  });

  testWidgets('the sand mark moves to the word he picks', (tester) async {
    var index = 0;
    await show(
      tester,
      StatefulBuilder(
        builder: (context, setState) => Scaffold(
          body: AppFrame(
            name: const HouseName('Recall'),
            labels: const ['Study', 'Read', 'Stats'],
            index: index,
            onSelect: (value) => setState(() => index = value),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    final mark = find.descendant(
      of: find.byType(HouseWordsBar),
      matching: find.byKey(const ValueKey('mark')),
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
  });
}
