import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/core/widgets/book/book_page.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

/// The unfolded phone is the folded one with more room: one page, the words
/// along the bottom, and nothing lost on the way from one to the other.
void main() {
  const folded = Size(411, 960);
  const upright = Size(790, 884);
  const turned = Size(884, 790);

  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(loadStudyFonts);

  void hold(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Widget app(Widget child, {double scale = 1}) => MaterialApp(
    theme: buildRecallTheme(RecallPalette.night),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: child,
  );

  Future<ReviewController> study(
    WidgetTester tester, {
    required Size size,
    double scale = 1,
    String back = 'Invented answer',
  }) async {
    final controller = ReviewController(
      api: FakeRecallApi([
        testCard(id: 1, front: 'Invented question', back: back),
        testCard(id: 2, front: 'The next question', back: 'More'),
      ]),
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      clock: () => DateTime.utc(2026, 12, 24, 12),
    );
    addTearDown(controller.dispose);
    await controller.load();
    hold(tester, size);
    await tester.pumpWidget(
      app(
        Scaffold(
          body: inFrame(
            controller,
            StudyScreen(controller: controller, nativeIos: false),
          ),
        ),
        scale: scale,
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  double top(WidgetTester tester, Finder at) => tester.getTopLeft(at).dy;

  for (final size in [upright, turned]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('one page at ${size.width.toInt()} with text x$scale', (
        tester,
      ) async {
        await study(tester, size: size, scale: scale);
        final question = find.byType(CardFace).first;
        final before = tester.getRect(question);
        await tester.tap(studyKey('Show answer'));
        await tester.pumpAndSettle();
        final answer = find.byKey(const ValueKey('study_answer_1'));

        expect(find.byType(FoldLine), findsNothing);
        expect(find.byType(HouseWordsSide), findsNothing);
        final words = tester.getRect(find.byType(HouseWordsBar));
        expect(words.bottom, size.height);
        // Under the question, in the same column, which has not moved.
        expect(tester.getRect(question), before);
        expect(top(tester, answer), greaterThan(before.bottom));
        expect(tester.getRect(answer).left, before.left);
        expect(before.width, HsLayout.measure);
        expect(before.center.dx, moreOrLessEquals(size.width / 2));
        // The strip stays under the thumb.
        final again = tester.getRect(studyKey('Again'));
        final easy = tester.getRect(studyKey('Easy'));
        expect(easy.right - again.left, lessThanOrEqualTo(HsBar.maxWidth));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('unfolding in the middle of a card keeps the answer and the '
      'place in it', (tester) async {
    final paragraphs = [
      for (var i = 0; i < 40; i++) 'Invented line number $i of a long answer.',
    ];
    final controller = await study(
      tester,
      size: folded,
      back: paragraphs.join('<br><br>'),
    );
    await tester.tap(studyKey('Show answer'));
    await tester.pumpAndSettle();
    final content = find.byKey(const ValueKey('study_content_1'));
    await tester.drag(content, const Offset(0, -900));
    await tester.pumpAndSettle();
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find.descendant(of: content, matching: find.byType(Scrollable)).first,
        )
        .position;
    double share() {
      final answer = find.byKey(const ValueKey('study_answer_1'));
      final view = tester.getRect(content);
      final box = tester.getRect(answer);
      return (view.top - box.top) / box.height;
    }

    final read = share();
    expect(read, greaterThan(.1));
    for (final size in [upright, turned, folded]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(controller.state.showBack, isTrue);
      expect(studyKey('Good'), findsOneWidget);
      expect(share(), moreOrLessEquals(read, epsilon: .04), reason: '$size');
      expect(position().pixels, greaterThan(0));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unfolding in the middle of an explainer keeps the paragraph', (
    tester,
  ) async {
    final page = ConceptPage(
      nodeId: 'invented',
      title: 'Invented page',
      bodyHtml: [
        for (var i = 0; i < 30; i++)
          '<b>Part $i.</b> ${'Invented words to read. ' * 14}',
      ].join('<br><br>'),
      updatedAt: DateTime.utc(2026, 12, 1),
    );
    hold(tester, folded);
    await tester.pumpWidget(
      app(PrimerScreen(page: page, conceptNodes: const [])),
    );
    await tester.pumpAndSettle();
    final part = find.byWidgetPredicate(
      (widget) => widget is CardFace && widget.html.contains('Part 12.'),
    );
    await tester.scrollUntilVisible(
      part,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(part);
    await tester.pumpAndSettle();
    final was = top(tester, part);
    for (final size in [upright, turned, folded]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(top(tester, part), moreOrLessEquals(was, epsilon: 60));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long list stays as far through', (tester) async {
    hold(tester, folded);
    await tester.pumpWidget(
      app(
        Scaffold(
          body: BookSpread(
            left: const SizedBox(height: 40),
            right: [
              SliverList.builder(
                itemCount: 300,
                itemBuilder: (_, i) =>
                    BookEntry(title: 'Entry $i', book: true, onTap: () {}),
              ),
            ],
          ),
        ),
      ),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    position.jumpTo(position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    int first() => tester
        .widgetList<BookEntry>(find.byType(BookEntry).hitTestable())
        .map((entry) => int.parse(entry.title.split(' ').last))
        .reduce((a, b) => a < b ? a : b);
    final was = first();
    expect(was, greaterThan(100));
    tester.view.physicalSize = upright;
    await tester.pumpAndSettle();
    expect((first() - was).abs(), lessThan(6));
  });
}
