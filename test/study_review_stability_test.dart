import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;

import 'package:health_anki_flutter/core/widgets/recall_surfaces.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:house_style/house_style.dart';

import 'support/recall_test_harness.dart';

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
  setUpAll(() async {
    if (!Platform.environment.containsKey('RECALL_REVIEW_CAPTURE')) return;
    await (FontLoader('packages/house_style/${HsType.family}')
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-Regular.ttf'),
          )
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-Medium.ttf'),
          )
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-SemiBold.ttf'),
          ))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final (width, scale) in [(360.0, 1.0), (390.0, 1.0), (320.0, 2.0)]) {
    testWidgets(
      'Undo and rating bounds stay fixed on reveal at ${width}dp ${scale}x',
      (tester) async {
        tester.view.physicalSize = Size(width, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final controller = _Controller()
          ..intervals = const {
            Rating.again: Duration(minutes: 10),
            Rating.hard: Duration(hours: 1, minutes: 30),
            Rating.good: Duration(days: 3),
            Rating.easy: Duration(days: 40),
          };
        controller.state = controller.state.copyWith(
          deckFilter: 1,
          decks: const [DeckRow(deckId: 1, name: 'Geometry practice')],
          index: 1,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: HsLayout.pageMargin,
                ),
                child: StudyScreen(
                  controller: controller,
                  nativeIos: false,
                  onOpenSettings: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final undo = find.byKey(const Key('recall_study_undo'));
        final ratings = [
          for (final label in ['Again', 'Hard', 'Good', 'Easy'])
            find.widgetWithText(FilledButton, label, skipOffstage: false),
        ];
        final like = find.byKey(const Key('recall_flag_like'));
        final dislike = find.byKey(const Key('recall_flag_dislike'));
        expect(like, findsNothing);
        expect(dislike, findsNothing);
        final reveal = find.text('Show answer');
        await tester.ensureVisible(reveal);
        await tester.pumpAndSettle();
        final undoBefore = tester.getRect(undo);
        final ratingsBefore = ratings.map(tester.getRect).toList();
        expect(tester.widget<IconButton>(undo).onPressed, isNotNull);
        expect(find.text('Good').hitTestable(), findsNothing);

        await tester.tap(reveal);
        await tester.pumpAndSettle();

        expect(controller.state.showBack, isTrue);
        expect(like, findsOneWidget);
        expect(dislike, findsOneWidget);
        expect(tester.getRect(undo), undoBefore);
        expect(ratings.map(tester.getRect), orderedEquals(ratingsBefore));
        expect(tester.getSize(undo).shortestSide, greaterThanOrEqualTo(48));
        for (final rating in ratings) {
          expect(tester.getSize(rating).shortestSide, greaterThanOrEqualTo(48));
        }
        await tester.ensureVisible(find.text('Easy'));
        await tester.pumpAndSettle();
        expect(
          ratings.every((rating) => rating.hitTestable().evaluate().isNotEmpty),
          isTrue,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final (size, scale) in [
    (const Size(390, 844), 1.0),
    (const Size(320, 740), 1.0),
    (const Size(360, 740), 2.0),
  ]) {
    testWidgets(
      '${size.width}dp ${scale}x keeps controls, count and card bounds stable between frames',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = _Controller();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            home: RepaintBoundary(
              key: const Key('study_capture'),
              child: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(scale),
                ),
                child: Scaffold(
                  body: Padding(
                    padding: const EdgeInsets.all(16),
                    child: StudyScreen(
                      controller: controller,
                      nativeIos: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byKey(const Key('recall_study_card'));
        final frame = tester.getRect(card);
        final like = find.byKey(const Key('recall_flag_like'));
        final dislike = find.byKey(const Key('recall_flag_dislike'));
        final undo = find.byKey(const Key('recall_study_undo'));
        expect(undo, findsOneWidget);
        expect(tester.widget<IconButton>(undo).onPressed, isNull);
        expect(like, findsNothing);
        expect(dislike, findsNothing);
        await _capture(tester, '${size.width.toInt()}-${scale}x-front');

        controller.flip();
        await tester.pump();
        expect(find.text('First answer'), findsOneWidget);
        expect(tester.getRect(card), frame);
        expect(like.hitTestable(), findsOneWidget);
        expect(dislike.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(like).right,
          lessThanOrEqualTo(tester.getRect(dislike).left),
        );
        expect(tester.getSize(like).shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(like);
        await tester.pump();
        expect(find.byIcon(Icons.thumb_up), findsOneWidget);
        expect(find.text('0 done'), findsOneWidget);
        expect(find.text('Liked · saved for Sunday review'), findsOneWidget);
        expect(tester.getRect(card), frame);
        await _capture(tester, '${size.width.toInt()}-${scale}x-liked');

        controller.showNotice('Synced reviews cannot be undone');
        for (final elapsed in [0, 16, 50, 120, 250]) {
          await tester.pump(Duration(milliseconds: elapsed));
          expect(find.text('0 done'), findsOneWidget);
          expect(tester.getRect(card), frame);
        }
        controller.showNotice(null);
        await controller.rate(Rating.good);
        for (final elapsed in [0, 16, 50, 120, 250]) {
          await tester.pump(Duration(milliseconds: elapsed));
          expect(find.text('First answer', skipOffstage: false), findsNothing);
          expect(
            find.text('First question', skipOffstage: false),
            findsNothing,
          );
          expect(
            find.text('A longer second question that wraps on a phone.'),
            findsOneWidget,
          );
          expect(find.text('1 done'), findsOneWidget);
          expect(tester.getRect(card), frame);
        }
        expect(tester.widget<IconButton>(undo).onPressed, isNotNull);
        expect(tester.takeException(), isNull);
        await _capture(tester, '${size.width.toInt()}-${scale}x-next');
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final (width, scale) in [(360.0, 1.0), (320.0, 2.0)]) {
    testWidgets(
      'thumbs appearing on reveal leave Undo and More options in place at '
      '${width}dp ${scale}x',
      (tester) async {
        tester.view.physicalSize = Size(width, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = _Controller();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: StudyScreen(controller: controller, nativeIos: false),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final undo = find.byKey(const Key('recall_study_undo'));
        final menu = find.byTooltip('More options');
        final before = [tester.getRect(undo), tester.getRect(menu)];
        expect(find.byKey(const Key('recall_flag_like')), findsNothing);

        controller.flip();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('recall_flag_like')), findsOneWidget);
        expect([tester.getRect(undo), tester.getRect(menu)], before);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final (width, scale, stacked) in [
    (412.0, 1.0, false),
    (320.0, 1.0, true),
    (412.0, 2.0, true),
  ]) {
    testWidgets(
      'the study title shares its row with the actions only when it fits at '
      '${width}dp ${scale}x',
      (tester) async {
        tester.view.physicalSize = Size(width, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = _Controller();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: StudyScreen(
                controller: controller,
                nativeIos: false,
                onOpenSettings: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final title = tester.getRect(
          find.byKey(const Key('recall_study_title')),
        );
        final menu = tester.getRect(find.byTooltip('More options'));
        expect(menu.top >= title.bottom, stacked);
        if (!stacked) {
          // Settings stays beside the menu instead of floating left of the
          // empty thumb slots.
          final settings = tester.getRect(find.byType(RecallSettingsButton));
          final undo = tester.getRect(
            find.byKey(const Key('recall_study_undo')),
          );
          expect(settings.left, greaterThanOrEqualTo(undo.right));
          expect(settings.right, lessThanOrEqualTo(menu.left));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
