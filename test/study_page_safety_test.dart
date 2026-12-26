import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import 'package:house_style/house_style.dart';
import 'package:health_anki_flutter/core/widgets/frame/main_button.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/study_pad.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/recall_head.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

// Fast hands on the study page. The page turns for about a quarter of a second
// and its keys move for a fifth, while the next card is already the live one.
// A tap or key in that time must never cost him review history.

const _phone = Size(390, 844);
const _open = Size(1200, 800);

Future<({ReviewController controller, FakeRecallApi api})> _study(
  WidgetTester tester, {
  Size size = _phone,
  bool still = false,
  String tags = '',
  String? back,
  String? nextFront,
  int cards = 3,
  int undoLimit = 1,
  double scale = 1,
  bool offline = true,
  bool places = false,
  LocalReviewStore? store,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final api =
      FakeRecallApi([
          for (var id = 1; id <= cards; id++)
            testCard(
              id: id,
              front: id == 2 && nextFront != null
                  ? nextFront
                  : 'Synthetic question $id',
              back: back ?? 'Synthetic answer $id',
              tags: tags,
            ),
        ])
        ..failApplyFlag = true
        ..conceptPages = [
          ConceptPage(
            nodeId: 'invented',
            title: 'Invented page',
            bodyHtml: 'Synthetic explanation. ' * 200,
            updatedAt: DateTime.utc(2026, 11, 1),
          ),
        ];
  final controller = ReviewController(
    api: api,
    engine: FsrsEngine(),
    store: store ?? LocalReviewStore(),
    clock: () => DateTime.utc(2026, 12, 22, 12),
    reviewUndoLimit: undoLimit,
  );
  addTearDown(controller.dispose);
  await controller.load();
  if (offline) {
    // Nothing is sent, so the device's own list holds every saved rating.
    api.beforeQueue = () async => throw StateError('Synthetic offline fetch');
    await controller.refresh();
  }
  final study = StudyScreen(controller: controller, api: api, nativeIos: false);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildRecallTheme(RecallPalette.night),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: still,
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(body: places ? inFrame(controller, study) : study),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, api: api);
}

/// A device that keeps every rating but once refuses to take one back out.
class _RefusingStore extends LocalReviewStore {
  bool refuse = true;

  @override
  Future<({bool removed, int remaining})> removeEntry(
    Object clientId, {
    String? ownerScope,
    SavedQueue? restored,
  }) async {
    if (refuse) throw const LocalOutboxWriteException('invented refusal');
    return super.removeEntry(
      clientId,
      ownerScope: ownerScope,
      restored: restored,
    );
  }
}

Future<List<(Object?, Object?)>> _saved(ReviewController controller) async => [
  for (final entry in await controller.store.outbox())
    (entry['card_id'], entry['rating']),
];

void main() {
  // Real letters: the test font is far wider and would exaggerate a line.
  setUpAll(loadStudyFonts);

  testWidgets('two quick Spaces never rate an answer that was not shown yet', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(tester);
    // Both presses land in one frame, as they do while a heavy page is drawn.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(await _saved(controller), isEmpty);
    expect(controller.state.current?.id, 1);
    expect(find.text('Synthetic answer 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the answer waits out of sight and out of hearing', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    const answer = 'Synthetic answer 1';
    // Set already, so that showing it only has to unfold it.
    expect(find.text(answer, skipOffstage: false), findsOneWidget);
    expect(find.text(answer), findsNothing);
    expect(find.semantics.byLabel(RegExp(answer)), findsNothing);
    expect(await _saved(controller), isEmpty);
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    expect(find.text(answer), findsOneWidget);
    expect(find.semantics.byLabel(RegExp(answer)), findsOne);
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in [_phone, _open]) {
    testWidgets('the next question waits in private at $size', (tester) async {
      final (:controller, api: _) = await _study(tester, size: size);
      await tester.tap(find.text('Show answer'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      const next = 'Synthetic question 2';
      final staged = find.text(next, skipOffstage: false);
      expect(staged, findsOneWidget);
      expect(find.text(next), findsNothing);
      expect(find.semantics.byLabel(RegExp(next)), findsNothing);
      expect(
        find.text('Synthetic answer 2', skipOffstage: false),
        findsNothing,
      );
      expect(await _saved(controller), isEmpty);
      final front = tester.element(staged);
      await tester.tap(find.text('Good'));
      await tester.pumpAndSettle();
      expect(find.text(next), findsOneWidget);
      expect(tester.element(find.text(next)), same(front));
      expect(find.semantics.byLabel(RegExp(next)), findsOne);
      expect(await _saved(controller), [(1, Rating.good.value)]);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('preparing text never fetches a picture early', (tester) async {
    const image = '<IMG src="https://example.invalid/test.png" alt="ink">';
    await _study(
      tester,
      nextFront: 'Look at this $image',
      back: 'Here it is $image',
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(
      find.textContaining('Here it is', skipOffstage: false),
      findsNothing,
    );
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('study_card_2'), skipOffstage: false),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a slow second Space doesn’t rate, a number key does', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(await _saved(controller), isEmpty);
    expect(controller.state.showBack, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pumpAndSettle();
    expect(await _saved(controller), [(1, Rating.hard.value)]);
    // And Space rates again once the answer has been there a moment.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(await _saved(controller), [
      (1, Rating.hard.value),
      (2, Rating.good.value),
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a number key never rates an answer that was not shown yet', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
    await tester.pumpAndSettle();
    expect(await _saved(controller), isEmpty);
    expect(controller.state.current?.id, 1);
    await tester.pumpWidget(const SizedBox());
  });

  for (final still in [false, true]) {
    testWidgets(
      'a double tap on Show answer only shows it (reduced motion: $still)',
      (tester) async {
        final (:controller, api: _) = await _study(tester, still: still);
        final spot =
            tester.getCenter(find.text('Show answer')) + const Offset(60, 0);
        await tester.tapAt(spot);
        await tester.pump(const Duration(milliseconds: 90));
        await tester.tapAt(spot);
        await tester.pumpAndSettle();
        expect(await _saved(controller), isEmpty);
        expect(controller.state.current?.id, 1);
        expect(controller.state.showBack, isTrue);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a slow second tap on Show answer doesn’t rate either, and the '
        'keys stay awake (reduced motion: $still)', (tester) async {
      final (:controller, api: _) = await _study(tester, still: still);
      final spot = tester.getCenter(find.text('Show answer'));
      await tester.tapAt(spot);
      await tester.pump();
      for (final (wait, word) in [
        (150, 'Good'),
        (110, 'Good'),
        (100, 'Again'),
        (100, 'Easy'),
      ]) {
        await tester.pump(Duration(milliseconds: wait));
        final key = tester.widget<PadKey>(studyKey(word));
        expect(key.onPressed, isNotNull, reason: 'It never looks switched off');
        await tester.tapAt(tester.getCenter(studyKey(word)));
        await tester.pump();
        expect(await _saved(controller), isEmpty, reason: '$word after $wait');
        expect(controller.state.current?.id, 1);
      }
      // Half a second after the answer came up, a tap counts.
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(tester.getCenter(studyKey('Good')));
      await tester.pumpAndSettle();
      expect(await _saved(controller), [(1, Rating.good.value)]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a double tap on Good saves once and hides the next answer '
        '(reduced motion: $still)', (tester) async {
      final (:controller, api: _) = await _study(tester, still: still);
      await tester.tap(find.text('Show answer'));
      await tester.pumpAndSettle();
      final spot = tester.getCenter(find.text('Good'));
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 90));
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(await _saved(controller), [(1, Rating.good.value)]);
      expect(controller.state.current?.id, 2);
      expect(controller.state.showBack, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final (size, wait, how) in [
    (_phone, 210, 'a tap'),
    (_open, 0, 'Space'),
  ]) {
    {
      testWidgets(
        '$how opens the next card while the last one is still turning',
        (tester) async {
          final (:controller, api: _) = await _study(
            tester,
            size: size,
            tags: 'node::invented',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(find.text('Read: Invented page'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
          await tester.pump();
          await tester.pump();
          expect(controller.state.current?.id, 2);
          await tester.pump(Duration(milliseconds: wait));
          if (how == 'Space') {
            await tester.sendKeyEvent(LogicalKeyboardKey.space);
          } else {
            await tester.tap(find.text('Show answer'));
          }
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(controller.state.showBack, isTrue);
          expect(find.text('Synthetic answer 2'), findsOneWidget);
          expect(find.text('Read: Invented page'), findsOneWidget);
          expect(await _saved(controller), [(1, Rating.good.value)]);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets(
    'closing and reopening the facing explainer keeps Space working',
    (tester) async {
      final (:controller, api: _) = await _study(
        tester,
        size: _open,
        tags: 'node::invented',
      );
      Finder explainer() => find.byType(PrimerContent);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.pumpAndSettle();
      expect(explainer(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(explainer(), findsOneWidget);
      expect(await _saved(controller), isEmpty);
      expect(controller.state.current?.id, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets('unsent reviews colour the dot, the name tells why, and an '
        'answer stays readable to its end at ${scale}x', (tester) async {
      final semantics = tester.ensureSemantics();
      final (:controller, :api) = await _study(
        tester,
        back: '${'Synthetic paragraph.<br>' * 60}Last line',
        tags: 'node::invented',
        cards: 2,
        scale: scale,
        offline: false,
      );
      expect(find.semantics.byLabel('Recall, all well'), findsOne);
      // The server refuses the first rating for good, so it stays unsent.
      api.beforeApplyReview = () async => throw const PostgrestException(
        message: 'invented refusal',
        code: '23514',
      );
      controller.flip();
      await controller.rate(Rating.good);
      await controller.syncPending();
      controller.flip();
      await tester.pumpAndSettle();

      expect(
        find.semantics.byLabel('Recall, needs you. ${RecallName.unsent}'),
        findsOne,
      );
      final said = find.text(RecallName.unsent);
      expect(said, findsNothing);
      await tester.tap(find.byType(HouseName));
      await tester.pumpAndSettle();
      expect(said, findsOneWidget);
      // A tap beside it puts it away, and the card is as he left it.
      await tester.tapAt(const Offset(200, 20));
      await tester.pumpAndSettle();
      expect(said, findsNothing);
      expect(studyKey('Good').hitTestable(), findsOneWidget);

      final content = find.byKey(const ValueKey('study_content_2'));
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: content, matching: find.byType(Scrollable)),
          )
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const ValueKey('study_answer_2'))).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(StudyPad)).top),
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Back puts the facing explainer away and stays on the card', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(
      tester,
      size: _open,
      tags: 'node::invented',
    );
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read: Invented page'));
    await tester.pumpAndSettle();
    expect(find.byType(PrimerContent), findsOneWidget);
    // True means the app handled Back; false would close the whole app.
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(PrimerContent), findsNothing);
    expect(find.text('Synthetic answer 1'), findsOneWidget);
    expect(controller.state.showBack, isTrue);
    expect(await _saved(controller), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an Undo the phone refuses says so and can be tried again', (
    tester,
  ) async {
    final store = _RefusingStore();
    final (:controller, api: _) = await _study(tester, store: store);
    controller.flip();
    await controller.rate(Rating.good);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    // Nothing is lost: the rating is still there.
    expect(await _saved(controller), [(1, Rating.good.value)]);
    expect(tester.takeException(), isNull);
    expect(find.text('Couldn’t undo. Try again.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    // And once the phone lets go of it, the same Undo works.
    store.refuse = false;
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(await _saved(controller), isEmpty);
    expect(controller.state.current?.id, 1);
    expect(find.text('Undo'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (width, scale) in [(320.0, 1.0), (360.0, 1.5), (393.0, 2.0)]) {
    testWidgets('Undo fits the top line without moving anything else at '
        '${width}dp ${scale}x', (tester) async {
      final (:controller, api: _) = await _study(
        tester,
        size: Size(width, 800),
        scale: scale,
        places: true,
      );
      List<Rect> head() => [
        for (final part in [
          find.byType(HouseName),
          for (final label in ['Study', 'Read', 'Stats']) find.text(label),
          find.byTooltip('More options'),
        ])
          tester.getRect(part),
      ];
      final before = head();
      controller.flip();
      await controller.rate(Rating.good);
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsOneWidget);
      // A line that is too long for the screen reports itself here.
      expect(tester.takeException(), isNull);
      expect(head(), before);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Undo in the middle of the page turn brings back that card', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(tester);
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(controller.state.current?.id, 2);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(controller.state.current?.id, 1);
    expect(controller.state.showBack, isFalse);
    expect(find.text('Synthetic question 1'), findsOneWidget);
    expect(find.text('Synthetic question 2'), findsNothing);
    expect(find.text('Undo'), findsNothing);
    expect(await _saved(controller), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final key in ['U', 'Ctrl+Z']) {
    testWidgets('$key undoes one rating a press, also when held', (
      tester,
    ) async {
      final (:controller, api: _) = await _study(tester, undoLimit: 3);
      for (var card = 1; card <= 2; card++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
        await tester.pumpAndSettle();
      }
      expect(await _saved(controller), [
        (1, Rating.hard.value),
        (2, Rating.hard.value),
      ]);
      final letter = key == 'U'
          ? LogicalKeyboardKey.keyU
          : LogicalKeyboardKey.keyZ;
      if (key != 'U') {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.sendKeyDownEvent(letter);
      await tester.pumpAndSettle();
      await tester.sendKeyRepeatEvent(letter);
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(letter);
      if (key != 'U') {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.pumpAndSettle();
      expect(controller.state.current?.id, 2);
      expect(await _saved(controller), [(1, Rating.hard.value)]);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a sheet opened on one card never acts on the next one', (
    tester,
  ) async {
    final (:controller, api: _) = await _study(tester);
    await tester.tap(find.text('Show answer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    unawaited(controller.rate(Rating.good));
    await tester.pumpAndSettle();
    expect(controller.state.current?.id, 2);
    await tester.tap(find.text('Hide it until Sunday'));
    await tester.pumpAndSettle();
    expect(controller.state.current?.id, 2);
    expect(await controller.store.flagOutbox(), isEmpty);
    expect(await _saved(controller), [(1, Rating.good.value)]);
    await tester.pumpWidget(const SizedBox());
  });
}
