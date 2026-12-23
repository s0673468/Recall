import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';

import 'support/recall_test_harness.dart';

// Undo takes back the last rating or mark. A refresh only changes where the
// card appears, and an Undo that can't do it always says so.

/// The phone's storage, which can refuse, throw or go blind.
class _Disk extends InMemorySharedPreferencesStore {
  _Disk() : super.withData({});

  /// Called before each write; returns false to refuse it.
  bool Function(String key)? onWrite;

  /// Called after each write was stored.
  void Function(String key)? afterWrite;
  void Function()? onRead;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (onWrite?.call(key) == false) return false;
    final stored = await super.setValue(valueType, key, value);
    afterWrite?.call(key);
    return stored;
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    onRead?.call();
    return super.getAllWithParameters(parameters);
  }
}

const _failure = 'invented storage failure';
bool _isOutbox(String key) => key.contains('recall_outbox_v1');
bool _isQueue(String key) => key.contains('recall_snapshot_v1');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.utc(2026, 10, 26, 12);
  late _Disk disk;

  setUp(() {
    final previous = SharedPreferencesStorePlatform.instance;
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = disk = _Disk();
    addTearDown(() {
      SharedPreferencesStorePlatform.instance = previous;
      SharedPreferences.resetStatic();
    });
  });

  ReviewController open(FakeRecallApi api, {LocalReviewStore? store}) {
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(clock: () => now),
      store: store ?? LocalReviewStore(),
      clock: () => now,
      reviewSendTimeout: const Duration(milliseconds: 50),
      reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
      reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<(ReviewController, FakeRecallApi)> session({int cards = 4}) async {
    final api = FakeRecallApi([
      for (var id = 1; id <= cards; id++)
        testCard(id: id, state: 2, due: now.subtract(const Duration(days: 1))),
    ]);
    final controller = open(api);
    await controller.load();
    return (controller, api);
  }

  Future<void> rate(
    ReviewController controller, [
    Rating rating = Rating.good,
  ]) async {
    controller.flip();
    await controller.rate(rating);
    await controller.store.outbox(); // the saved queue has followed
  }

  List<int> ahead(ReviewController controller) => [
    for (final card in controller.state.queue.skip(controller.state.index))
      card.id,
  ];

  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 1000 && !ready(); i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(ready(), isTrue);
  }

  group('while cards are loading', () {
    test('an Undo pressed before the sending keeps its rating home', () async {
      final (controller, api) = await session();
      await rate(controller);
      await rate(controller);
      final fetching = Completer<void>();
      api.beforeQueue = () => fetching.future;

      final loading = controller.refresh();
      final undoing = controller.undo();
      await undoing;
      expect(controller.state.current?.id, 2);
      fetching.complete();
      await loading;

      expect(api.applied.map((e) => e['card_id']), [1]);
      expect(ahead(controller), [2, 3, 4]);
      expect(controller.state.current?.lastReview, testCard(id: 2).lastReview);
      expect(controller.flagNotice, isNull);
      expect(await controller.store.outbox(), isEmpty);
    });

    test('a refresh that begins during an Undo waits for it', () async {
      final (controller, api) = await session();
      await rate(controller);
      final undoing = controller.undo();
      final loading = controller.refresh();
      expect(controller.undoInFlight, isTrue);
      await Future.wait([undoing, loading]);
      expect(api.applied, isEmpty);
      expect(ahead(controller), [1, 2, 3, 4]);
      expect(controller.state.reviewedThisSession, 0);
    });

    test('a rating that a failed refresh left behind comes back in front of '
        'the next queue', () async {
      final (controller, api) = await session();
      await rate(controller);
      await rate(controller);
      // The first rating's sending fails, the second never gets its turn,
      // and the cards themselves do arrive.
      api.failApplyReview = true;
      await controller.refresh();
      expect(ahead(controller), [3, 4]);
      expect(controller.canUndo, isTrue);

      await controller.undo();

      expect(ahead(controller), [2, 3, 4]);
      expect((await controller.store.outbox()).single['card_id'], 1);
      // Card 1 may have been received, so there is nothing left to undo.
      expect(controller.canUndo, isFalse);
    });

    test('a mark can still be taken back, and its card leads', () async {
      final (controller, api) = await session();
      await controller.hideCurrent('delete');
      await controller.syncPending(preserveUndo: true);
      await controller.refresh();
      expect(ahead(controller), [2, 3, 4]);
      expect(controller.canUndo, isTrue);

      await controller.undo();
      expect(ahead(controller), [1, 2, 3, 4]);
      await controller.syncPending();
      expect(api.dismissedFlags, [api.flagged.single['client_id']]);
    });

    test(
      'Undo not pressed: the ratings go, and the button with them',
      () async {
        final (controller, api) = await session();
        await rate(controller);
        await controller.refresh();
        expect(api.applied, hasLength(1));
        expect(controller.canUndo, isFalse);
        expect(controller.flagNotice, isNull);
      },
    );
  });

  test('offline, Undo still works after a refresh that failed', () async {
    final (controller, api) = await session();
    await rate(controller);
    await rate(controller);
    api
      ..failApplyReview = true
      ..beforeQueue = () async => throw StateError('offline');
    await controller.refresh();
    expect(controller.state.offline, isTrue);
    await controller.undo();
    expect(ahead(controller), [2, 3, 4]);
    expect(controller.flagNotice, isNull);
  });

  test('a connection lost while sending says the rating may be sent', () async {
    final (controller, api) = await session();
    await rate(controller);
    final id = (await controller.store.outbox()).single['client_id'] as Object;
    // The attempt is on record and the reply never came.
    await controller.store.markReviewAttempted(id);
    expect(controller.canUndo, isTrue);
    await controller.undo();
    expect(controller.flagNotice, ReviewController.undoMaybeSentNotice);
    expect(controller.canUndo, isFalse);
    expect(ahead(controller), [2, 3, 4]);
    expect(controller.state.reviewedThisSession, 1);
    expect(await controller.store.outbox(), hasLength(1));
    expect(api.applied, isEmpty);
  });

  test('a mark another device also made says it is undone', () async {
    final (controller, api) = await session();
    await controller.hideCurrent('dislike');
    await controller.syncPending(preserveUndo: true);
    api.flagged.add({
      'card_id': 1,
      'reason': 'dislike',
      'client_id': 'invented-other-device',
    });
    await controller.refresh();
    await controller.undo();
    expect(controller.flagNotice, ReviewController.undoneNotice);
    expect(ahead(controller), [2, 3, 4]);
    expect(controller.canUndo, isFalse);
  });

  group('when the app is closed during an Undo', () {
    /// What the next start shows without a connection.
    Future<ReviewController> restart() async {
      SharedPreferences.resetStatic();
      final api = FakeRecallApi(const [])
        ..failApplyReview = true
        ..beforeQueue = () async => throw StateError('offline');
      final controller = open(api);
      await controller.load();
      return controller;
    }

    test('the card is there as it was before the rating', () async {
      final (controller, _) = await session();
      final before = controller.state.current!;
      await rate(controller);
      // The app dies the moment the rating is gone.
      late Map<String, Object> left;
      final gone = Completer<void>();
      disk.afterWrite = (key) {
        if (_isOutbox(key) && !gone.isCompleted) gone.complete();
      };
      unawaited(gone.future.then((_) async => left = await disk.getAll()));
      await controller.undo();
      disk
        ..afterWrite = null
        ..onWrite = null;
      await disk.clear();
      for (final entry in left.entries) {
        await disk.setValue('String', entry.key, entry.value);
      }

      final next = await restart();
      expect(ahead(next), [1, 2, 3, 4]);
      expect(next.state.current!.lastReview, before.lastReview);
      expect(next.state.current!.due, before.due);
      expect(next.state.current!.stability, before.stability);
      expect(next.canUndo, isFalse);
    });

    test('or the rating still stands, and nothing in between', () async {
      final (controller, _) = await session();
      await rate(controller);
      // Only the first of the two writes made it.
      disk.onWrite = (key) => !_isOutbox(key);
      disk.onRead = null;
      var writes = 0;
      disk.afterWrite = (key) {
        if (_isQueue(key)) writes++;
      };
      final snapshot = await controller.store.loadSnapshot();
      await controller.undo();
      disk
        ..onWrite = null
        ..afterWrite = null;
      expect(writes, 2, reason: 'the saved queue went back too');
      final after = await controller.store.loadSnapshot();
      expect(after!.queue.map((c) => c.id), snapshot!.queue.map((c) => c.id));

      final next = await restart();
      expect(ahead(next), [2, 3, 4]);
      expect(await next.store.outbox(), hasLength(1));
    });
  });

  group("when the phone can't save", () {
    test('the rating stands, the button stays and it says so', () async {
      final (controller, api) = await session();
      await rate(controller);
      disk.onWrite = (key) => !_isOutbox(key);
      await controller.undo();
      expect(controller.flagNotice, ReviewController.undoNotSavedNotice);
      expect(controller.canUndo, isTrue);
      expect(ahead(controller), [2, 3, 4]);
      expect(controller.state.reviewedThisSession, 1);

      disk.onWrite = null;
      await controller.undo();
      expect(controller.flagNotice, isNull);
      expect(ahead(controller), [1, 2, 3, 4]);
      expect(await controller.store.outbox(), isEmpty);
      await controller.syncPending();
      expect(api.applied, isEmpty);
    });

    test('a saved queue that is refused does not stop the Undo', () async {
      final (controller, _) = await session();
      await rate(controller);
      disk.onWrite = (key) => !_isQueue(key);
      await controller.undo();
      expect(ahead(controller), [1, 2, 3, 4]);
      expect(await controller.store.outbox(), isEmpty);
    });

    test('a mark stands, the button stays and it says so', () async {
      final (controller, _) = await session();
      await controller.hideCurrent('delete');
      await controller.syncPending(preserveUndo: true);
      disk.onWrite = (_) => throw PlatformException(code: _failure);
      await controller.undo();
      expect(controller.flagNotice, ReviewController.undoNotSavedNotice);
      expect(controller.canUndo, isTrue);
      expect(ahead(controller), [2, 3, 4]);

      disk.onWrite = null;
      await controller.undo();
      expect(ahead(controller), [1, 2, 3, 4]);
      expect(controller.canUndo, isFalse);
    });
  });

  group("when the phone can't tell whether it saved", () {
    test(
      'a second look that finds the rating gone finishes the Undo',
      () async {
        final (controller, api) = await session();
        await rate(controller);
        disk.afterWrite = (key) {
          if (_isOutbox(key)) throw PlatformException(code: _failure);
        };
        await controller.undo();
        disk.afterWrite = null;
        expect(controller.flagNotice, isNull);
        expect(ahead(controller), [1, 2, 3, 4]);
        await controller.syncPending();
        expect(api.applied, isEmpty);
      },
    );

    for (final written in [false, true]) {
      test('without a second look the rating stands, whether or not it was '
          'removed (${written ? 'it was' : 'it was not'})', () async {
        final (controller, api) = await session();
        await rate(controller, Rating.hard);
        void blind(String key) {
          if (!_isOutbox(key)) return;
          disk.onRead = () => throw PlatformException(code: _failure);
          throw PlatformException(code: _failure);
        }

        if (written) {
          disk.afterWrite = blind;
        } else {
          disk.onWrite = (key) {
            blind(key);
            return true;
          };
        }
        await controller.undo();
        expect(controller.flagNotice, ReviewController.undoNotSavedNotice);
        expect(controller.canUndo, isTrue);
        expect(ahead(controller), [2, 3, 4]);

        disk
          ..onRead = null
          ..onWrite = null
          ..afterWrite = null;
        expect((await controller.store.outbox()).single['rating'], 2);
        if (written) {
          // Left alone, it is sent once like any other rating.
          await controller.syncPending();
          await controller.syncPending();
          expect(api.server.reviewLog, hasLength(1));
          expect(await controller.store.outbox(), isEmpty);
        } else {
          await controller.undo();
          expect(ahead(controller), [1, 2, 3, 4]);
          expect(await controller.store.outbox(), isEmpty);
        }
      });
    }

    test('a later rating keeps the doubtful one in its place', () async {
      final (controller, api) = await session();
      await rate(controller);
      disk.afterWrite = (key) {
        if (!_isOutbox(key)) return;
        disk.onRead = () => throw PlatformException(code: _failure);
        throw PlatformException(code: _failure);
      };
      await controller.undo();
      disk
        ..onRead = null
        ..afterWrite = null;
      await rate(controller);
      SharedPreferences.resetStatic();
      expect((await LocalReviewStore().outbox()).map((e) => e['card_id']), [
        1,
        2,
      ]);
      await controller.syncPending();
      expect(api.applied.map((e) => e['card_id']), [1, 2]);
      expect(await controller.store.outbox(), isEmpty);
    });
  });

  test('three ratings come back one by one across a new queue', () async {
    final (controller, api) = await session(cards: 5);
    api.failApplyReview = true;
    for (var i = 0; i < 4; i++) {
      await rate(controller);
    }
    await until(() => controller.canUndo);
    api.failApplyReview = true;
    await controller.refresh();
    expect(ahead(controller), [5]);
    for (final expected in [
      [4, 5],
      [3, 4, 5],
      [2, 3, 4, 5],
    ]) {
      expect(controller.canUndo, isTrue);
      await controller.undo();
      expect(ahead(controller), expected);
    }
    expect(controller.canUndo, isFalse);
    expect(controller.state.reviewedThisSession, 1);
    expect((await controller.store.outbox()).single['card_id'], 1);
  });
}
