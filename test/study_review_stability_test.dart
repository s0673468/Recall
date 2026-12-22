import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;

import 'package:health_anki_flutter/core/widgets/frame/app_name.dart';
import 'package:health_anki_flutter/core/widgets/frame/app_places.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/study_pad.dart';
import 'package:house_style/house_style.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

// Presentation fixture only: no account or service is accessed.
class _Controller extends ChangeNotifier implements ReviewController {
  @override
  ReviewState state = ReviewState(
    loading: false,
    decks: const [DeckRow(deckId: 1, name: 'Synthetic study')],
    queue: [
      testCard(id: 1, front: 'First question', back: 'First answer'),
      testCard(
        id: 2,
        front: 'A longer second question that wraps on a phone.',
        back: 'Second answer',
      ),
    ],
  );
  @override
  bool get canUndo => state.index > 0;
  @override
  Duration? get studyPace => null;
  @override
  bool get undoInFlight => false;
  @override
  bool get rateInFlight => false;
  @override
  bool get likeInFlight => false;
  @override
  bool currentLiked = false;
  @override
  String? flagNotice;

  @override
  void flip() {
    state = state.copyWith(showBack: true);
    notifyListeners();
  }

  Map<Rating, Duration> intervals = const {};

  @override
  Map<Rating, Duration> previewCurrentIntervals() => intervals;

  @override
  Future<void> rate(
    Rating rating, {
    ({ReviewCard card, Duration? interval})? presentation,
  }) async {
    currentLiked = false;
    flagNotice = null;
    state = state.copyWith(
      index: state.index + 1,
      showBack: false,
      reviewedToday: 1,
      reviewedThisSession: 1,
      pendingSync: 1,
    );
    notifyListeners();
  }

  @override
  Future<void> toggleLike() async {
    currentLiked = !currentLiked;
    flagNotice = 'Liked · saved for Sunday review';
    notifyListeners();
  }

  void showNotice(String? text) {
    flagNotice = text;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _capture(WidgetTester tester, String name) async {
  final output = Platform.environment['RECALL_REVIEW_CAPTURE'];
  if (output == null) return;
  await expectLater(
    find.byKey(const Key('study_capture')),
    matchesGoldenFile(Uri.file('$output/$name.png')),
  );
}

void main() {
  // Real letters, so what fits and what moves is what he would see.
  setUpAll(() async {
    await loadStudyFonts();
    if (!Platform.environment.containsKey('RECALL_REVIEW_CAPTURE')) return;
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  const second = 'A longer second question that wraps on a phone.';

  Future<_Controller> pumpStudy(
    WidgetTester tester, {
    required Size size,
    required double scale,
    int index = 0,
    bool places = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Controller();
    controller.state = controller.state.copyWith(index: index);
    addTearDown(controller.dispose);
    final study = StudyScreen(controller: controller, nativeIos: false);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHouseTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: RepaintBoundary(
          key: const Key('study_capture'),
          child: Scaffold(
            body: places
                ? AppFrame(
                    labels: const ['Study', 'Read', 'Stats'],
                    index: 0,
                    onSelect: (_) {},
                    child: study,
                  )
                : study,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  final undo = find.widgetWithText(TextButton, 'Undo');
  final menu = find.byTooltip('More options');

  for (final (width, scale) in [(360.0, 1.0), (390.0, 1.0), (320.0, 2.0)]) {
    testWidgets('Good takes the place of Show answer and nothing else moves at '
        '${width}dp ${scale}x', (tester) async {
      final controller = await pumpStudy(
        tester,
        size: Size(width, 780),
        scale: scale,
        index: 1,
      );
      controller.intervals = const {
        Rating.again: Duration(minutes: 10),
        Rating.hard: Duration(hours: 1, minutes: 30),
        Rating.good: Duration(days: 3),
        Rating.easy: Duration(days: 40),
      };
      final others = [
        for (final word in ['Again', 'Hard', 'Easy']) studyKey(word),
      ];
      List<Rect> still() => [
        for (final part in [undo, menu, find.text(second), ...others])
          tester.getRect(part),
      ];
      final before = still();
      final reveal = tester.getRect(studyKey('Show answer'));
      expect(tester.widget<TextButton>(undo).onPressed, isNotNull);
      expect(find.text('Good'), findsNothing);
      for (final key in others) {
        expect(key.hitTestable(), findsNothing);
      }

      await tester.tap(find.text('Show answer'));
      await tester.pumpAndSettle();

      expect(controller.state.showBack, isTrue);
      expect(find.text('Show answer'), findsNothing);
      expect(still(), before);
      final good = tester.getRect(studyKey('Good'));
      expect(reveal.expandToInclude(good), reveal);
      // One row: the thumb that opened the answer already rests on Good.
      if (scale == 1) expect(good.contains(reveal.center), isTrue);
      expect(tester.getSize(undo).shortestSide, greaterThanOrEqualTo(48));
      expect(tester.getSize(menu).shortestSide, greaterThanOrEqualTo(48));
      for (final key in [...others, studyKey('Good')]) {
        expect(tester.getSize(key).shortestSide, greaterThanOrEqualTo(48));
        expect(key.hitTestable(), findsOneWidget);
      }
      // Only the four words: never how long until he sees the card again.
      expect(
        tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(StudyPad),
                matching: find.byType(Text),
              ),
            )
            .map((word) => word.data),
        unorderedEquals(['Again', 'Hard', 'Good', 'Easy']),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (size, scale) in [
    (const Size(390, 844), 1.0),
    (const Size(320, 740), 1.0),
    (const Size(360, 740), 2.0),
  ]) {
    testWidgets(
      '${size.width}dp ${scale}x keeps head, question and keys stable between frames',
      (tester) async {
        final controller = await pumpStudy(tester, size: size, scale: scale);
        final name = '${size.width.toInt()}-${scale}x';
        final pad = find.byType(StudyPad);
        final question = find.text('First question');
        List<Rect> frame() => [
          for (final part in [menu, pad, question]) tester.getRect(part),
        ];
        final before = frame();
        expect(undo, findsNothing);
        await _capture(tester, '$name-front');

        controller.flip();
        await tester.pump();
        expect(find.text('First answer'), findsOneWidget);
        expect(frame(), before);
        await tester.pumpAndSettle();
        await tester.tap(await findInStudyMenu(tester, 'Like this card'));
        await tester.pumpAndSettle();
        expect(controller.currentLiked, isTrue);
        expect(studyCount, findsNothing);
        expect(find.text('Liked · saved for Sunday review'), findsOneWidget);
        expect(frame(), before);
        await _capture(tester, '$name-liked');

        controller.showNotice('Synced reviews cannot be undone');
        for (final elapsed in [0, 16, 50, 120, 250]) {
          await tester.pump(Duration(milliseconds: elapsed));
          expect(studyCount, findsNothing);
          expect(frame(), before);
        }
        controller.showNotice(null);
        await tester.pumpAndSettle();
        expect(frame(), before);

        // The next question lies in its place from the first frame. The old
        // page may still be turning away over it, but only as a picture.
        await controller.rate(Rating.good);
        final semantics = tester.ensureSemantics();
        final next = find.text(second);
        Rect? place;
        for (final elapsed in [0, 16, 50, 120, 250]) {
          await tester.pump(Duration(milliseconds: elapsed));
          expect(next, findsOneWidget);
          expect(tester.getRect(next), place ??= tester.getRect(next));
          expect(question.hitTestable(), findsNothing);
          expect(find.semantics.byLabel('First question'), findsNothing);
          expect(find.semantics.byLabel('First answer'), findsNothing);
          expect(find.semantics.byLabel(second), findsOne);
          expect(find.text('Second answer', skipOffstage: false), findsNothing);
          expect(studyCount, findsNothing);
          expect(
            [tester.getRect(menu), tester.getRect(pad)],
            [before[0], before[1]],
          );
        }
        semantics.dispose();
        expect(find.text('First question', skipOffstage: false), findsNothing);
        expect(find.text('First answer', skipOffstage: false), findsNothing);
        expect(tester.widget<TextButton>(undo).onPressed, isNotNull);
        expect(tester.takeException(), isNull);
        await _capture(tester, '$name-next');
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  group('frame', () {
    final name = find.byType(AppName);
    final words = [
      for (final label in ['Study', 'Read', 'Stats'])
        find.widgetWithText(InkWell, label),
    ];

    for (final (width, scale) in [(360.0, 1.0), (412.0, 1.3), (320.0, 2.0)]) {
      testWidgets('Undo appearing and going leaves the frame in place at '
          '${width}dp ${scale}x', (tester) async {
        final controller = await pumpStudy(
          tester,
          size: Size(width, 780),
          scale: scale,
          places: true,
        );
        List<Rect> frame() => [
          for (final part in [name, menu, ...words]) tester.getRect(part),
        ];
        final before = frame();
        expect(undo, findsNothing);
        controller.flip();
        await tester.pumpAndSettle();
        expect(frame(), before);
        await controller.rate(Rating.good);
        await tester.pumpAndSettle();
        expect(undo, findsOneWidget);
        expect(frame(), before);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final (width, scale) in [
      (412.0, 1.0),
      (360.0, 1.0),
      (412.0, 2.0),
      (320.0, 2.0),
    ]) {
      testWidgets(
        'the name, Undo and the menu share one line, the places another, at '
        '${width}dp ${scale}x',
        (tester) async {
          await pumpStudy(
            tester,
            size: Size(width, 780),
            scale: scale,
            index: 1,
            places: true,
          );
          for (final parts in [
            [name, undo, menu],
            words,
          ]) {
            final line = [for (final part in parts) tester.getRect(part)];
            expect(line.first.left, greaterThanOrEqualTo(0));
            expect(line.last.right, lessThanOrEqualTo(width));
            for (final (index, part) in line.indexed) {
              expect(part.shortestSide, greaterThanOrEqualTo(48));
              expect(part.center.dy, moreOrLessEquals(line.first.center.dy));
              if (index > 0) {
                expect(part.left, greaterThanOrEqualTo(line[index - 1].right));
              }
            }
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });
}
