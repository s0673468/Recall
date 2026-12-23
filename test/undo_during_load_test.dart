import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

import 'support/recall_test_harness.dart';

// The app opens on the saved queue and he studies at once, while the fresh
// queue and the list of hidden cards are still on their way.

final _now = DateTime.utc(2026, 10, 26, 12);

ReviewCard _due(int id) =>
    testCard(id: id, state: 2, due: _now.subtract(const Duration(days: 1)));

/// Answers with what is due, as the server does.
class _Api extends FakeRecallApi {
  _Api(super.queue);

  final asked = Completer<void>();

  @override
  Future<List<ReviewCard>> fetchQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    int newLimit = 20,
    NewOrder order = NewOrder.oldestFirst,
    Set<int> excludeCardIds = const {},
  }) async {
    if (!asked.isCompleted) asked.complete();
    return [
      for (final card in await super.fetchQueue(
        deckId: deckId,
        includedDeckIds: includedDeckIds,
        newLimit: newLimit,
        order: order,
        excludeCardIds: excludeCardIds,
      ))
        if (!card.due!.isAfter(_now)) card,
    ];
  }
}

Future<void> _pause() => Future<void>.delayed(const Duration(milliseconds: 30));

Future<void> _rate(ReviewController controller) async {
  controller.flip();
  await controller.rate(Rating.good);
}

List<int> _ahead(ReviewController controller) => [
  for (final card in controller.state.queue.skip(controller.state.index))
    card.id,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({ReviewController controller, _Api api, LocalReviewStore store})>
  saved() async {
    SharedPreferences.setMockInitialValues({});
    final cards = [for (var id = 1; id <= 8; id++) _due(id)];
    final store = LocalReviewStore();
    await store.saveSnapshot(
      decks: const [DeckRow(deckId: 1, name: 'Invented')],
      queue: cards,
    );
    final api = _Api(cards)..server.seed(_due(99));
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: store,
      clock: () => _now,
      reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
      reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
    );
    addTearDown(controller.dispose);
    return (controller: controller, api: api, store: store);
  }

  /// Opens on the saved queue while a rating from last time is being sent. The
  /// fresh queue is only asked for after that.
  Future<
    ({
      ReviewController controller,
      _Api api,
      LocalReviewStore store,
      Completer<void> older,
      Future<void> load,
    })
  >
  opened() async {
    final (:controller, :api, :store) = await saved();
    await enqueuePendingReview(store: store, api: api, card: _due(99));
    final older = Completer<void>();
    api.beforeApplyReview = () => older.future;
    final load = controller.load();
    while (controller.state.current == null) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    return (
      controller: controller,
      api: api,
      store: store,
      older: older,
      load: load,
    );
  }

  /// Opens while the server still looks up what another device has hidden: 1.
  Future<
    ({
      ReviewController controller,
      _Api api,
      Completer<void> hidden,
      Future<void> load,
    })
  >
  openedBeforeHiddenCards() async {
    final (:controller, :api, store: _) = await saved();
    api.flagged.add({'card_id': 1, 'reason': 'dislike', 'client_id': 'other'});
    final asked = Completer<void>();
    final hidden = Completer<void>();
    api.onFetchHidden = () {
      if (!asked.isCompleted) asked.complete();
      return hidden.future;
    };
    final load = controller.load();
    await asked.future;
    return (controller: controller, api: api, hidden: hidden, load: load);
  }

  for (final hide in [true, false]) {
    test('the fresh queue ends Undo on the saved one, '
        '${hide ? 'after a hidden card' : 'the older send refused'}', () async {
      final (:controller, :api, :store, :older, :load) = await opened();
      await _rate(controller); // 1
      await _rate(controller); // 2
      if (hide) await controller.hideCurrent('dislike'); // 3
      expect(controller.canUndo, isTrue);
      hide ? older.complete() : older.completeError(StateError('invented'));
      await load;
      final fresh = _ahead(controller);
      expect(fresh.first, hide ? 4 : 3);
      expect(controller.canUndo, isFalse);

      // Going back from here never skips a card that still waits.
      await _rate(controller);
      await _rate(controller);
      while (controller.canUndo) {
        await controller.undo();
      }
      expect(_ahead(controller), fresh);
      api.beforeApplyReview = null;
      await controller.syncPending();
      expect(api.applied.map((entry) => entry['card_id']), [99, 1, 2]);
      expect(await store.outbox(), isEmpty);
    });
  }

  for (final (name, takingBack, early) in [
    ('while the hide is being sent', false, false),
    ('while it is being taken back', true, false),
    ('from before the fresh queue was asked for', false, true),
  ]) {
    test(
      'a running Undo of a deletion outlives the fresh queue, $name',
      () async {
        final (:controller, :api, store: _, :older, :load) = await opened();
        final network = Completer<void>();
        takingBack
            ? api.beforeDismissFlag = () => network.future
            : api.beforeApplyFlag = () => network.future;
        final queue = Completer<void>();
        api.beforeQueue = () => queue.future;
        await _rate(controller); // 1
        await controller.hideCurrent('delete'); // 2
        late final Future<void> undo;
        if (early) {
          undo = controller.undo();
          await _pause();
        }
        older.complete();
        await api.asked.future;
        await _pause();
        if (!early) undo = controller.undo();
        await _pause();
        queue.complete();
        await load;
        network.complete();
        await undo;
        await _pause();

        expect(controller.hiddenCardIds, isEmpty);
        expect(_ahead(controller), [2, 3, 4, 5, 6, 7, 8]);
        final marked = api.flagged
            .map((flag) => flag['client_id'])
            .where((id) => !api.dismissedFlags.contains(id));
        expect(marked, isEmpty, reason: 'still marked for deletion');
      },
    );
  }

  for (final fails in [false, true]) {
    test('Undo never brings back a card another device has hidden, '
        'fresh queue ${fails ? 'fails' : 'on its way'}', () async {
      final (:controller, :api, :hidden, :load) =
          await openedBeforeHiddenCards();
      final queue = Completer<void>();
      api.beforeQueue = () => queue.future;
      await _rate(controller); // 1
      await _rate(controller); // 2
      hidden.complete();
      await _pause();
      if (fails) {
        queue.completeError(StateError('invented'));
        await load;
      }
      expect(controller.hiddenCardIds, {1});
      // What came after it can still be taken back.
      await controller.undo();
      expect(controller.state.current?.id, 2);
      expect(controller.canUndo, isFalse);
      if (!fails) {
        queue.complete();
        await load;
      }
      expect(controller.state.current?.id, 2);
      api.beforeQueue = null;
      await controller.syncPending();
      expect(api.applied.map((entry) => entry['card_id']), [1]);
    });
  }

  test('a card hidden elsewhere does not stop a running Undo', () async {
    final (:controller, :api, :hidden, :load) = await openedBeforeHiddenCards();
    final network = Completer<void>();
    api.beforeApplyFlag = () => network.future;
    await _rate(controller); // 1
    await controller.hideCurrent('delete'); // 2
    final undo = controller.undo();
    await _pause();
    hidden.complete();
    await load;
    network.complete();
    await undo;
    expect(controller.hiddenCardIds, {1});
    expect(controller.state.current?.id, 2);
    expect(controller.canUndo, isFalse);
  });
}
