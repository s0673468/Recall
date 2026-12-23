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
import 'package:health_anki_flutter/features/review/data/models.dart'
    show ReviewCard;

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

  late DateTime now;
  late _Disk disk;

  setUp(() {
    now = DateTime.utc(2026, 10, 26, 12);
    final previous = SharedPreferencesStorePlatform.instance;
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = disk = _Disk();
    addTearDown(() {
      SharedPreferencesStorePlatform.instance = previous;
      SharedPreferences.resetStatic();
    });
  });

  ReviewController open(
    FakeRecallApi api, {
    LocalReviewStore? store,
    Future<void> Function(Future<void> Function())? producer,
  }) {
    final controller = ReviewController(
      api: api,
      reviewProducer: producer,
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
    for (final refuse in [false, true]) {
      test(
        'same-deck refresh waits for a delayed rating, refused: $refuse',
        () async {
          final entered = Completer<void>();
          final release = Completer<void>();
          final api = FakeRecallApi([testCard(id: 1), testCard(id: 2)]);
          final controller = open(
            api,
            producer: (write) async {
              entered.complete();
              await release.future;
              await write();
            },
          );
          await controller.load();
          await controller.store.outbox();
          api.failApplyReview = true;
          api.beforeQueue = () async => throw StateError('offline');
          if (refuse) disk.onWrite = (key) => !_isOutbox(key);
          controller.flip();
          final rating = controller.rate(Rating.good);
          await entered.future;
          final loading = controller.refresh();
          release.complete();
          if (refuse) {
            await expectLater(
              rating,
              throwsA(isA<LocalOutboxWriteException>()),
            );
          } else {
            await rating;
          }
          await loading;
          expect(controller.state.loading, isFalse);
          expect(controller.state.showBack, refuse);
          expect(ahead(controller), refuse ? [1, 2] : [2]);
          expect(await controller.store.outbox(), hasLength(refuse ? 0 : 1));
          if (refuse) {
            expect(controller.flagNotice, ReviewController.saveRefusedNotice);
          }
        },
      );
    }

    test('failure before the first rating ID leaves a visible retry', () async {
      final (controller, api) = await session();
      disk.onWrite = (key) {
        if (key.contains('recall_install_id')) {
          throw PlatformException(code: _failure);
        }
        return true;
      };
      controller.flip();
      final rating = controller.rate(Rating.good);
      final reload = controller.refresh();
      await expectLater(rating, throwsA(isA<StudyActionNotSavedException>()));
      await reload;
      expect(controller.flagNotice, ReviewController.saveRefusedNotice);
      expect(controller.state.showBack, isTrue);
      expect(await controller.store.outbox(), isEmpty);
      disk.onWrite = null;
      await controller.rate(Rating.good);
      await controller.syncPending();
      expect(api.applied.map((e) => e['card_id']), [1]);
    });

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

    test(
      'a late queue cannot offer a rating delivered during refresh',
      () async {
        final (controller, api) = await session();
        api.deckCounts = {1: (due: 4, neu: 0)};
        await controller.refresh();
        await rate(controller);
        api.failApplyReview = true;
        final release = Completer<void>();
        api.beforeQueue = () => release.future;
        final loading = controller.refresh();
        await until(() => api.queueFetches == 3);
        api.failApplyReview = false;
        await controller.syncPending();
        expect(api.applied, hasLength(1));
        // Return the stale schedule that the query saw before delivery.
        api.server.cards.clear();
        release.complete();
        await loading;
        expect(controller.state.globalDueCount, 3);
        expect((await controller.store.loadSnapshot())!.globalDueCount, 3);
        expect(ahead(controller), [2, 3, 4]);
        expect(await controller.store.outbox(), isEmpty);
      },
    );

    for (final omitted in [true, false]) {
      test('a later successful refresh respects a server '
          '${omitted ? "exclusion" : "future retry"}', () async {
        final (controller, api) = await session();
        await rate(controller);
        await controller.undo();
        expect(ahead(controller).first, 1);
        if (omitted) {
          api.queue.removeAt(0);
        } else {
          api.server.cards[1]!
            ..lastReview = now
            ..state = 3
            ..due = now.add(const Duration(minutes: 10))
            ..stability = 3
            ..difficulty = 5;
        }
        await controller.refresh();
        expect(ahead(controller), [2, 3, 4]);
      });
    }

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
        ..failFetchHidden = true
        ..failApplyFlag = true
        ..failDismissFlag = true
        ..failApplyReview = true
        ..beforeQueue = () async => throw StateError('offline');
      final controller = open(api);
      await controller.load();
      return controller;
    }

    Future<void> restore(Map<String, Object> image) async {
      await disk.clear();
      for (final entry in image.entries) {
        await disk.setValue('String', entry.key, entry.value);
      }
    }

    // A mature card graduates on Good. A new card would enter a timed
    // learning step and never exercise the ordinary due queue.
    Future<(ReviewController, FakeRecallApi)> matureSession({
      int cards = 4,
    }) async {
      final api = FakeRecallApi([
        for (var id = 1; id <= cards; id++)
          testCard(
            id: id,
            state: 2,
            stability: 4,
            difficulty: 5,
            reps: 3,
            lastReview: now.subtract(const Duration(days: 5)),
            due: now.subtract(const Duration(days: 1)),
          ),
      ]);
      final controller = open(api);
      await controller.load();
      return (controller, api);
    }

    for (final oldRow in [false, true]) {
      test(
        'a flush cannot offer the same Good again, old row: $oldRow',
        () async {
          final (controller, api) = await matureSession();
          await rate(controller);
          api.deckCounts = {1: (due: 7, neu: 0)};
          api.beforeQueue = () async {
            if (oldRow) api.server.cards.remove(1);
          };
          await controller.refresh();
          await controller.store.outbox();
          expect(api.applied.map((e) => e['card_id']), [1]);
          expect(controller.state.globalDueCount, 7);
          expect(ahead(controller), [2, 3, 4]);
          expect(ahead(await restart()), [2, 3, 4]);
          // No receipt from this load may suppress a later independent read.
          api.server.cards.remove(1);
          await controller.refresh();
          expect(ahead(controller), [1, 2, 3, 4]);
        },
      );
    }

    for (final change in [
      'newer review',
      'reschedule',
      'revalidation',
      'edit',
      'replacement',
      'due again',
    ]) {
      test('a flush respects a server $change', () async {
        final (controller, api) = await matureSession();
        await rate(controller);
        api.beforeQueue = () async {
          final row = api.server.cards[1]!;
          switch (change) {
            case 'newer review':
              row.lastReview = now.add(const Duration(hours: 1));
              now = row.due = now.add(const Duration(hours: 2));
            case 'reschedule':
              row.due = now;
            case 'revalidation':
              api.queue[0] = api.queue.first.asContentRevalidationPending();
            case 'edit':
            case 'replacement':
              api.server.cards.remove(1);
              api.queue[0] = ReviewCard.fromJson({
                ...api.queue.first.toJson(),
                if (change == 'edit') 'front': 'Revised',
                if (change == 'replacement') 'guid': 'replacement',
              });
            case 'due again':
              now = row.due!;
          }
        };
        await controller.refresh();
        await controller.store.outbox();
        expect(ahead(controller), [1, 2, 3, 4]);
        expect(ahead(await restart()), [1, 2, 3, 4]);
        if (change == 'edit') {
          expect(controller.state.current!.front, 'Revised');
        }
        if (change == 'revalidation') {
          expect(controller.state.current!.contentRevalidationPending, isTrue);
        }
      });
    }

    test(
      'a stale row after Again keeps the timed retry and its wake-up',
      () async {
        final (controller, api) = await matureSession(cards: 1);
        await rate(controller, Rating.again);
        final due = DateTime.parse(
          (await controller.store.outbox()).single['due'],
        );
        api.beforeQueue = () async {
          api.server.cards.remove(1);
        };
        await controller.refresh();
        await controller.store.outbox();
        expect(ahead(controller), isEmpty);
        expect(ahead(await restart()), isEmpty);
        now = due;
        controller.addListener(() {});
        expect(ahead(controller), [1]);
        expect(controller.state.current!.due, due);
        expect(ahead(await restart()), [1]);
      },
    );

    for (final withdraw in [false, true]) {
      test('a failed hidden-list save cannot reverse a delivered '
          '${withdraw ? "withdrawal" : "hide"} offline', () async {
        final (controller, _) = await session();
        if (withdraw) {
          await controller.hideCurrent('dislike');
          await controller.syncPending();
        }
        var refused = false;
        disk.onWrite = (key) {
          if (!refused && key.contains('recall_hidden_cards')) {
            refused = true;
            return false;
          }
          return true;
        };
        if (withdraw) {
          await controller.undo();
        } else {
          await controller.hideCurrent('delete');
        }
        await controller.syncPending();
        expect(refused, isTrue);
        expect(await controller.store.flagOutbox(), isEmpty);
        disk.onWrite = null;
        final next = await restart();
        expect(ahead(next), withdraw ? [1, 2, 3, 4] : [2, 3, 4]);
      });
    }

    test('after refresh the withdrawal is the single point of change '
        'at every write boundary', () async {
      final (controller, _) = await session();
      await controller.hideCurrent('delete');
      await controller.syncPending();
      await controller.refresh();
      await controller.store.flagOutbox();
      final images = <(bool, Future<Map<String, Object>>)>[];
      var withdrawn = false;
      disk.afterWrite = (key) {
        if (key.contains('flag_outbox')) withdrawn = true;
        images.add((withdrawn, disk.getAll()));
      };
      await controller.undo();
      await controller.syncPending();
      disk.afterWrite = null;
      expect(images.map((image) => image.$1), containsAll([false, true]));
      for (final (committed, image) in images) {
        await restore(await image);
        final next = await restart();
        expect(ahead(next), committed ? [1, 2, 3, 4] : [2, 3, 4]);
        expect(next.canUndo, isFalse);
      }
    });

    test('a refused primary snapshot preserves the pre-Again schedule '
        'only for its owner and yields to the next save', () async {
      final (controller, _) = await session();
      final original = controller.state.current!;
      await rate(controller, Rating.again);
      disk.onWrite = (key) => !_isQueue(key);
      await controller.undo();
      final store = controller.store;
      final owner = store.activeOwnerScope;
      final other = LocalReviewStore();
      await other.activateOwner('invented-other-owner');
      expect(await other.loadSnapshot(), isNull);
      disk.onWrite = null;
      final next = await restart();
      expect(next.store.activeOwnerScope, owner);
      expect(ahead(next), [1, 2, 3, 4]);
      expect(next.state.current!.due, original.due);
      expect(next.state.current!.stability, original.stability);
      await rate(next);
      expect(ahead(await restart()), [2, 3, 4]);
    });

    for (final mark in [false, true]) {
      test('when neither queue copy can be saved, the '
          '${mark ? "mark" : "rating"} can be retried', () async {
        final (controller, _) = await session();
        if (mark) {
          await controller.hideCurrent('delete');
          await controller.syncPending();
          await controller.refresh();
        } else {
          await rate(controller);
        }
        disk.onWrite = (key) =>
            !_isQueue(key) &&
            !key.contains('recall_queue_recovery') &&
            !key.contains('recall_undo_cards');
        await controller.undo();
        expect(controller.flagNotice, ReviewController.undoNotSavedNotice);
        expect(controller.canUndo, isTrue);
        expect(ahead(controller), [2, 3, 4]);
        disk.onWrite = null;
        await controller.undo();
        expect(ahead(controller), [1, 2, 3, 4]);
        expect(controller.canUndo, isFalse);
      });
    }

    test('three Undos compose when both full queue writes fail', () async {
      final (controller, _) = await session();
      for (var i = 0; i < 3; i++) {
        await rate(controller);
      }
      disk.onWrite = (key) => !_isQueue(key) && !key.contains('queue_recovery');
      for (var i = 0; i < 3; i++) {
        await controller.undo();
      }
      expect(await controller.store.outbox(), isEmpty);
      expect(ahead(await restart()), [1, 2, 3, 4]);
      final other = LocalReviewStore();
      await other.activateOwner('unrelated-owner');
      expect(await other.loadSnapshot(), isNull);
      disk.onWrite = null;
      await controller.store.saveSnapshot(decks: const [], queue: const []);
      expect((await controller.store.loadSnapshot())!.queue, isEmpty);
      expect(
        (await disk.getAll()).keys.where(
          (key) => key.contains('recall_undo_cards'),
        ),
        isEmpty,
      );
    });

    for (final savedFirst in [false, true]) {
      test(
        'outbox-only Undo counts each rating once, first saved: $savedFirst',
        () async {
          final (controller, api) = await session();
          api.deckCounts = {1: (due: 4, neu: 0)};
          await controller.refresh();
          await controller.store.outbox();
          if (savedFirst) await rate(controller);
          disk.onWrite = _isOutbox;
          if (!savedFirst) await rate(controller);
          await rate(controller);
          await rate(controller);
          expect((await controller.store.loadSnapshot())!.globalDueCount, 1);
          await controller.undo();
          expect(ahead(controller), [3, 4]);
          expect(controller.state.globalDueCount, 2);
          expect((await controller.store.loadSnapshot())!.globalDueCount, 2);
          await controller.undo();
          expect(ahead(controller), [2, 3, 4]);
          expect(controller.state.globalDueCount, 3);
          disk.onWrite = null;
          final next = await restart();
          expect(ahead(next), [2, 3, 4]);
          expect(next.state.globalDueCount, 3);
          await controller.syncPending();
          expect(api.applied.map((e) => e['card_id']), [1]);
          expect((await restart()).state.globalDueCount, 3);
        },
      );
    }

    test(
      'a confirmed remote hide removes a later question even offline',
      () async {
        final (controller, api) = await session();
        await rate(controller);
        await controller.undo();
        controller.flip();
        api.flagged.add({
          'card_id': 3,
          'reason': 'dislike',
          'client_id': 'other',
        });
        api.beforeQueue = () async => throw StateError('offline');
        await controller.refresh();
        expect(controller.state.showBack, isTrue);
        await controller.rate(Rating.good);
        await rate(controller);
        expect(ahead(controller), [4]);
        expect(ahead(await restart()), [4]);
      },
    );

    test(
      'only the overlapping Undo moves ahead of a fresh due order',
      () async {
        final (controller, api) = await session();
        await rate(controller);
        await rate(controller);
        api.queue
          ..removeAt(0)
          ..sort((a, b) => b.id.compareTo(a.id));
        final loading = controller.refresh();
        await controller.undo();
        await loading;
        await controller.store.outbox();
        expect(api.applied.map((e) => e['card_id']), [1]);
        expect(ahead(controller), [2, 4, 3]);
        expect(ahead(await restart()), [2, 4, 3]);
        await controller.refresh();
        expect(ahead(controller), [4, 3, 2]);
        await controller.store.outbox();
        expect(ahead(await restart()), [4, 3, 2]);
      },
    );

    test('a fresh future retry cannot be pinned ahead by Undo', () async {
      final (controller, api) = await session();
      await rate(controller);
      api.server.cards[1]!
        ..lastReview = now
        ..state = 3
        ..due = now.add(const Duration(minutes: 10))
        ..stability = 3
        ..difficulty = 5;
      final loading = controller.refresh();
      await controller.undo();
      await loading;
      await controller.store.outbox();
      expect(ahead(controller), [2, 3, 4]);
      expect(ahead(await restart()), [2, 3, 4]);
    });

    test('overlapping omission lasts one load and survives restart', () async {
      final (controller, api) = await session();
      await rate(controller);
      final gate = Completer<void>();
      api.beforeQueue = () => gate.future;
      api.queue.removeAt(0);
      final loading = controller.refresh();
      await controller.undo();
      gate.complete();
      await loading;
      expect(ahead(controller), [1, 2, 3, 4]);
      expect(await controller.store.outbox(), isEmpty);
      expect(ahead(await restart()), [1, 2, 3, 4]);
      await controller.refresh();
      expect(ahead(controller), [2, 3, 4]);
      await controller.store.outbox();
      expect(ahead(await restart()), [2, 3, 4]);
    });

    test('a durable earlier card needs no new queue write', () async {
      final (controller, _) = await session();
      await controller.store.outbox();
      disk.onWrite = (key) => _isOutbox(key);
      await rate(controller);
      await controller.undo();
      expect(await controller.store.outbox(), isEmpty);
      disk.onWrite = null;
      expect(ahead(await restart()), [1, 2, 3, 4]);
    });

    for (final fallback in [0, 1, 2]) {
      test(
        'restart at each rating Undo write, recovery copy $fallback',
        () async {
          final (controller, api) = await session();
          api.deckCounts = {1: (due: 4, neu: 0)};
          await controller.refresh();
          final before = controller.state.current!;
          await rate(controller);
          final images = <(bool, Future<Map<String, Object>>)>[];
          var removed = false;
          disk.onWrite = (key) =>
              fallback == 0 ||
              (!_isQueue(key) &&
                  (fallback == 1 || !key.contains('queue_recovery')));
          disk.afterWrite = (key) {
            if (_isOutbox(key)) removed = true;
            images.add((removed, disk.getAll()));
          };
          await controller.undo();
          disk
            ..afterWrite = null
            ..onWrite = null;
          expect(images.map((image) => image.$1), containsAll([false, true]));
          for (final (committed, image) in images) {
            await restore(await image);
            final next = await restart();
            expect(next.canUndo, isFalse);
            expect(next.state.globalDueCount, committed ? 4 : 3);
            expect(ahead(next), committed ? [1, 2, 3, 4] : [2, 3, 4]);
            expect(await next.store.outbox(), hasLength(committed ? 0 : 1));
            if (committed) {
              expect(next.state.current!.lastReview, before.lastReview);
              expect(next.state.current!.due, before.due);
              expect(next.state.current!.stability, before.stability);
            }
          }
        },
      );
    }

    for (final rating in [Rating.good, Rating.again]) {
      test('delivery after a kill between Undo writes settles '
          'the earlier ${rating.name} card before the next restart', () async {
        final controller = open(
          FakeRecallApi([
            for (var id = 1; id <= 4; id++)
              testCard(
                id: id,
                state: 2,
                reps: 4,
                stability: 5,
                difficulty: 5,
                lastReview: now.subtract(const Duration(days: 7)),
                due: now.subtract(const Duration(days: 1)),
              ),
          ])..deckCounts = {1: (due: 4, neu: 0)},
        );
        await controller.load();
        await rate(controller, rating);
        final entry = (await controller.store.outbox()).single;
        Future<Map<String, Object>>? image;
        disk.afterWrite = (key) {
          if (_isQueue(key)) image ??= disk.getAll();
        };
        await controller.undo();
        disk.afterWrite = null;
        await restore(await image!);
        SharedPreferences.resetStatic();
        final store = LocalReviewStore();
        final api = FakeRecallApi(const []);
        final sender = open(api, store: store);
        await sender.syncPending();
        expect(await store.outbox(), isEmpty);
        expect(api.applied.single['client_id'], entry['client_id']);
        final next = await restart();
        expect(ahead(next), [2, 3, 4]);
        expect(next.state.globalDueCount, 3);
        final cached = (await next.store.loadSnapshot())!.queue;
        if (rating == Rating.again) {
          final step = cached.singleWhere((card) => card.id == 1);
          expect(step.due, DateTime.parse(entry['due']));
          expect(step.stability, entry['stability']);
        } else {
          expect(cached.map((card) => card.id), isNot(contains(1)));
        }
      });
    }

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

    test(
      'a lost withdrawal reply and one failed read still restore the card',
      () async {
        final (controller, api) = await session();
        await controller.hideCurrent('delete');
        await controller.syncPending();
        disk.afterWrite = (key) {
          if (!key.contains('flag_outbox')) return;
          disk.afterWrite = null;
          disk.onRead = () {
            disk.onRead = null;
            throw PlatformException(code: _failure);
          };
          throw PlatformException(code: _failure);
        };
        await controller.undo();
        expect(ahead(controller), [1, 2, 3, 4]);
        expect(controller.flagNotice, isNull);
        await controller.syncPending();
        expect(api.dismissedFlags, [api.flagged.single['client_id']]);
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
