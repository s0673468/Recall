import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/theme/recall_motion.dart';

import 'support/recall_test_harness.dart';

const _firstFront = 'Synthetic first question';
const _firstBack = 'Synthetic first answer';
const _secondFront = 'Synthetic second question';
const _secondBack = 'Synthetic second answer';
const _thirdFront = 'Synthetic third question';

/// Keep the real outbox write, but control both its start and its local ACK.
class _HeldReviewStore extends LocalReviewStore {
  final allowWrite = Completer<void>();
  final committed = Completer<void>();
  final allowAck = Completer<void>();
  int submissions = 0;
  int acknowledgements = 0;

  @override
  Future<int> enqueueReview(
    Map<String, dynamic> entry, {
    String? ownerScope,
    bool Function()? canWrite,
  }) async {
    submissions++;
    await allowWrite.future;
    final count = await super.enqueueReview(
      entry,
      ownerScope: ownerScope,
      canWrite: canWrite,
    );
    if (!committed.isCompleted) committed.complete();
    await allowAck.future;
    acknowledgements++;
    return count;
  }

  void release() {
    if (!allowWrite.isCompleted) allowWrite.complete();
    if (!allowAck.isCompleted) allowAck.complete();
  }
}

Future<
  ({ReviewController controller, FakeRecallApi api, _HeldReviewStore store})
>
_pumpStudy(
  WidgetTester tester, {
  Size size = const Size(800, 700),
  double scale = 1,
  bool still = false,
  bool offline = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final api = FakeRecallApi([
    testCard(id: 101, front: _firstFront, back: _firstBack),
    testCard(id: 102, front: _secondFront, back: _secondBack),
    testCard(id: 103, front: _thirdFront),
  ]);
  final store = _HeldReviewStore();
  final controller = ReviewController(
    api: api,
    engine: FsrsEngine(),
    store: store,
    clock: () => DateTime.utc(2026, 10, 25, 12),
  );
  addTearDown(() {
    store.release();
    controller.dispose();
  });
  await controller.load();
  if (offline) {
    // Preserve unsent ratings for the ACK and Undo assertions.
    api.beforeQueue = () async => throw StateError('Synthetic offline fetch');
    await controller.refresh();
    expect(controller.state.offline, isTrue);
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: buildHouseTheme(),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(scale),
          disableAnimations: still,
        ),
        child: Scaffold(
          body: StudyScreen(controller: controller, nativeIos: false),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, api: api, store: store);
}

Future<void> _reveal(WidgetTester tester) async {
  await tester.tap(find.text('Show answer'));
  await tester.pumpAndSettle();
}

/// What a screen reader finds on the page.
FinderBase<SemanticsNode> _spoken(String text) =>
    find.semantics.byLabel(RegExp(RegExp.escape(text)));

/// The next card is whole and live in this very frame. The words of the page
/// that is still turning away ([leaving]) can no longer be touched or read
/// out, and nothing of [unseen] is anywhere yet.
void _expectImmediateFront(
  WidgetTester tester,
  String front, {
  List<String> leaving = const [],
  required List<String> unseen,
}) {
  final question = find.text(front, skipOffstage: false);
  expect(question, findsOneWidget);
  expect(question.hitTestable(), findsOneWidget);
  for (final text in unseen) {
    expect(find.text(text, skipOffstage: false), findsNothing);
  }
  for (final text in leaving) {
    expect(find.text(text).hitTestable(), findsNothing, reason: text);
    expect(_spoken(text), findsNothing, reason: text);
  }
  expect(_spoken(front), findsOne);

  // Inspect effective rendered opacity, including any ancestor fade. Merely
  // finding the incoming text would also pass when it is still transparent.
  var opacity = 1.0;
  RenderObject? object = tester.renderObject(question);
  while (object != null) {
    if (object is RenderOpacity) opacity *= object.opacity;
    if (object is RenderAnimatedOpacity) opacity *= object.opacity.value;
    object = object.parent;
  }
  expect(opacity, 1.0, reason: 'The first frame must show the complete front');
  expect(tester.takeException(), isNull);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final layout in [
    (name: 'standard', size: const Size(800, 700), scale: 1.0, still: false),
    (
      name: 'short window',
      size: const Size(800, 360),
      scale: 1.0,
      still: false,
    ),
    (name: 'large text', size: const Size(390, 740), scale: 2.0, still: false),
    (name: 'no motion', size: const Size(390, 740), scale: 1.0, still: true),
  ]) {
    testWidgets(
      '${layout.name}: local ACK puts the next card up, whole, in one frame',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final (:controller, :store, api: _) = await _pumpStudy(
          tester,
          size: layout.size,
          scale: layout.scale,
          still: layout.still,
        );
        await _reveal(tester);

        // Both taps arrive before a rebuild can disable the rating controls.
        await tester.tap(find.text('Good'));
        await tester.tap(find.text('Good'));
        await tester.pump();
        expect(store.submissions, 1);
        expect(controller.rateInFlight, isTrue);
        expect(controller.state.current?.id, 101);
        expect(controller.state.showBack, isTrue);
        expect(find.text(_firstBack), findsOneWidget);
        expect(find.text(_secondFront), findsNothing);
        expect(await store.outbox(), isEmpty);

        store.allowWrite.complete();
        await tester.pump();
        expect(store.committed.isCompleted, isTrue);
        final durable = await LocalReviewStore().outbox();
        expect(durable, hasLength(1));
        expect(durable.single['card_id'], 101);
        expect(durable.single['rating'], Rating.good.value);
        expect(store.acknowledgements, 0);
        expect(controller.state.current?.id, 101);
        expect(controller.state.showBack, isTrue);
        expect(find.text(_firstBack), findsOneWidget);
        expect(find.text(_secondFront), findsNothing);

        store.allowAck.complete();
        await tester.idle();
        expect(controller.state.current?.id, 102);
        // Exactly one frame, and no time, between the ACK and the next card.
        await tester.pump();
        _expectImmediateFront(
          tester,
          _secondFront,
          // Without motion the old card is gone at once.
          leaving: [
            if (!layout.still) ...[_firstFront, _firstBack],
          ],
          unseen: [
            _secondBack,
            if (layout.still) ...[_firstFront, _firstBack],
          ],
        );
        expect(store.acknowledgements, 1);
        expect(store.submissions, 1);
        expect(controller.state.current?.id, 102);
        expect(controller.state.showBack, isFalse);
        expect(controller.state.reviewedThisSession, 1);
        expect(controller.rateInFlight, isFalse);
        expect(await LocalReviewStore().outbox(), hasLength(1));
        // Once the page has turned nothing of the old card is left.
        await tester.pump(RecallMotion.open + const Duration(milliseconds: 1));
        await tester.pump();
        _expectImmediateFront(
          tester,
          _secondFront,
          unseen: [_firstFront, _firstBack, _secondBack],
        );
        await tester.pumpWidget(const SizedBox());
        semantics.dispose();
      },
    );
  }

  testWidgets('card handoffs proceed while the network sender is held', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final (:controller, :api, :store) = await _pumpStudy(
      tester,
      offline: false,
    );
    final releaseSender = Completer<void>();
    var sends = 0;
    api.beforeApplyReview = () {
      sends++;
      return releaseSender.future;
    };
    addTearDown(() {
      if (!releaseSender.isCompleted) releaseSender.complete();
    });
    store.release();
    await _reveal(tester);
    await tester.tap(find.text('Good'));
    await tester.pump();
    _expectImmediateFront(
      tester,
      _secondFront,
      leaving: [_firstFront, _firstBack],
      unseen: [_secondBack],
    );
    expect(sends, 1);
    expect(releaseSender.isCompleted, isFalse);
    expect(api.applied, isEmpty);

    // The keys take a moment to become Show answer again.
    await tester.pumpAndSettle();
    await _reveal(tester);
    await tester.tap(find.text('Good'));
    await tester.pump();
    _expectImmediateFront(
      tester,
      _thirdFront,
      leaving: [_secondFront, _secondBack],
      unseen: [_firstFront, _firstBack],
    );
    expect(controller.state.reviewedThisSession, 2);
    expect(store.submissions, 2);
    expect(store.acknowledgements, 2);
    expect(sends, 1);
    expect(releaseSender.isCompleted, isFalse);
    expect(api.applied, isEmpty);
    expect(
      (await LocalReviewStore().outbox()).map((entry) => entry['card_id']),
      [101, 102],
    );

    releaseSender.complete();
    await tester.pump();
    // Drive the fake event loop while the automatic follow-up sender drains.
    // Awaiting its future directly would park fake-clock storage callbacks.
    for (var frame = 0; frame < 50 && api.applied.length < 2; frame++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(api.applied, hasLength(2));
    expect(controller.state.pendingSync, 0);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });
}
