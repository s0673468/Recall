import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show User;
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'support/recall_test_harness.dart';

User account(String id) => User(
  id: id,
  appMetadata: const {},
  userMetadata: const {},
  aud: 'test',
  createdAt: '2026-01-01',
);

class _Api extends FakeRecallApi {
  _Api() : super([testCard(id: 7)]) {
    user = account('one');
  }
  bool online = false;
  final rows = <(String, String), String?>{};
  final deliveries = <String>[];
  String? refusedNode;
  String? receipt;
  Future<void> Function()? beforeSave;

  @override
  Future<String?> pageFeedback(String owner, String node) async {
    if (!online) throw StateError('page_feedback unavailable');
    return rows[(owner, node)];
  }

  @override
  Future<String?> savePageFeedback(
    String owner,
    Map<String, dynamic> entry,
  ) async {
    final node = entry['node_id'] as String;
    if (!online || node == refusedNode) {
      throw StateError('page_feedback unavailable');
    }
    expect(owner, user!.id);
    deliveries.add(entry['client_id'] as String);
    await beforeSave?.call();
    return rows[(owner, node)] = receipt ?? entry['page_reason'] as String?;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late LocalReviewStore store;
  late ReviewController controller;
  var now = DateTime.utc(2036);
  Future<void> reopen() async {
    store = LocalReviewStore();
    await store.activateOwner('one');
    controller = ReviewController(
      api: api,
      store: store,
      engine: FsrsEngine(),
      clock: () => now,
    );
    addTearDown(controller.dispose);
  }

  Future<void> setup() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    now = DateTime.utc(2036);
    await reopen();
  }

  test(
    'two offline taps leave one durable choice and a clear replaces it',
    () async {
      await setup();
      await controller.savePageFeedback('a', 'wrong');
      await controller.savePageFeedback('a', 'helpful');
      final queued = (await store.flagOutbox()).single;
      expect(
        queued.keys,
        unorderedEquals(['node_id', 'page_reason', 'client_id']),
      );
      expect(queued['page_reason'], 'helpful');
      await reopen();
      expect(await controller.pageFeedback('a'), 'helpful');
      api.online = true;
      await controller.syncPending();
      expect(api.deliveries, [queued['client_id']]);
      expect(api.rows, {('one', 'a'): 'helpful'});
      expect(await store.flagOutbox(), isEmpty);
      api.online = false;
      await controller.savePageFeedback('a', 'confusing');
      await controller.savePageFeedback('a', null);
      await reopen();
      expect(await controller.pageFeedback('a'), isNull);
      api.online = true;
      await controller.syncPending();
      expect(api.rows, {('one', 'a'): null});
      expect(await store.flagOutbox(), isEmpty);
      api.online = false;
      expect(await controller.pageFeedback('a'), isNull);
    },
  );

  for (final year in [2026, 2046]) {
    test(
      'partial replay, offline restart and clock change to $year keep the new edit',
      () async {
        await setup();
        await controller.savePageFeedback('a', 'wrong');
        await controller.savePageFeedback('b', 'helpful');
        expect(await store.flagOutbox(), hasLength(2));
        api
          ..online = true
          ..refusedNode = 'b';
        await controller.syncPending();
        expect(api.rows, {('one', 'a'): 'wrong'});
        expect((await store.flagOutbox()).single['node_id'], 'b');
        api.online = false;
        now = DateTime.utc(year);
        await reopen();
        expect(await controller.pageFeedback('b'), 'helpful');
        // Edit the delivered page without first reading its cached value.
        await controller.savePageFeedback('a', 'confusing');
        await controller.savePageFeedback('b', 'too_long');
        expect(await store.flagOutbox(), hasLength(2));
        api
          ..online = true
          ..refusedNode = null;
        await controller.syncPending();
        expect(api.rows, {('one', 'a'): 'confusing', ('one', 'b'): 'too_long'});
        expect(api.deliveries, hasLength(3));
        expect(controller.currentPageFeedback('a'), 'confusing');
        expect(controller.currentPageFeedback('b'), 'too_long');
        expect(await store.flagOutbox(), isEmpty);
        api.online = false;
        await reopen();
        expect(await controller.pageFeedback('a'), 'confusing');
        expect(await controller.pageFeedback('b'), 'too_long');
      },
    );
  }

  test(
    'an in-flight response cannot replace or drain a newer pending tap',
    () async {
      await setup();
      await controller.savePageFeedback('a', 'wrong');
      final started = Completer<void>();
      final release = Completer<void>();
      api
        ..online = true
        ..beforeSave = () async {
          started.complete();
          await release.future;
        };
      final sending = controller.syncPending();
      await started.future;
      api.online = false;
      final replacement = controller.savePageFeedback('a', 'helpful');
      while (controller.currentPageFeedback('a') != 'helpful') {
        await Future<void>.delayed(Duration.zero);
      }
      release.complete();
      await Future.wait([sending, replacement]);
      expect(api.rows, {('one', 'a'): 'wrong'});
      expect(controller.currentPageFeedback('a'), 'helpful');
      expect((await store.flagOutbox()).single['page_reason'], 'helpful');
      now = DateTime.utc(2026);
      await reopen();
      expect(await controller.pageFeedback('a'), 'helpful');
      await controller.savePageFeedback('a', 'too_long');
      api
        ..online = true
        ..beforeSave = null;
      await controller.syncPending();
      expect(api.rows, {('one', 'a'): 'too_long'});
      expect(controller.currentPageFeedback('a'), 'too_long');
      expect(await store.flagOutbox(), isEmpty);
    },
  );

  test(
    'switching accounts discards only pending pages even on a cold start',
    () async {
      await setup();
      await controller.savePageFeedback('a', 'wrong');
      await store.enqueueFlag({
        'client_id': 'card',
        'card_id': 7,
        'reason': 'wrong',
      });
      api.user = account('two');
      final other = LocalReviewStore();
      await other.activateOwner('two');
      expect(await other.flagOutbox(), isEmpty);
      expect((await store.flagOutbox()).single['card_id'], 7);
      await store.activateOwner('two');
      api.online = true;
      await controller.syncPending();
      expect(api.rows, isEmpty);
      expect(await controller.pageFeedback('a'), isNull);
      await controller.savePageFeedback('a', 'confusing');
      api.online = false;
      await controller.savePageFeedback('b', 'helpful');
      api.user = account('one');
      await store.activateOwner('one');
      api.online = true;
      await controller.syncPending();
      expect(api.rows, {('two', 'a'): 'confusing'});
      expect(api.flagged.single['card_id'], 7);
      expect(await controller.pageFeedback('a'), isNull);
      await store.activateOwner('two');
      expect(await store.flagOutbox(), isEmpty);
    },
  );

  test(
    'an unavailable table leaves feedback pending until offline sign-out',
    () async {
      await setup();
      expect(await controller.pageFeedback('a'), isNull);
      await controller.savePageFeedback('a', 'helpful');
      await controller.syncPending();
      expect((await store.flagOutbox()).single['page_reason'], 'helpful');
      await controller.signOut();
      expect(api.signedOut, isTrue);
      expect(await store.flagOutbox(), isEmpty);
      expect(await controller.pageFeedback('a'), isNull);
      await reopen();
      api.online = true;
      await controller.syncPending();
      expect(api.rows, isEmpty);
    },
  );

  test('unsent card reports still protect the queue at sign-out', () async {
    await setup();
    await controller.savePageFeedback('a', 'helpful');
    await store.enqueueFlag({
      'client_id': 'card',
      'card_id': 7,
      'reason': 'wrong',
    });
    api.failApplyFlag = true;
    await expectLater(
      controller.signOut(),
      throwsA(isA<PendingSyncException>()),
    );
    expect(api.signedOut, isFalse);
    expect(await store.flagOutbox(), hasLength(2));
    api.failApplyFlag = false;
    await controller.signOut();
    expect(api.flagged.single['card_id'], 7);
    expect(api.signedOut, isTrue);
    expect(await store.flagOutbox(), isEmpty);
  });

  test('a refused page never blocks a later card report', () async {
    await setup();
    await controller.savePageFeedback('a', 'wrong');
    await store.enqueueFlag({
      'client_id': 'card-event',
      'card_id': 7,
      'guid': 'sample',
      'reason': 'wrong',
      'flagged_at': DateTime.utc(2026).toIso8601String(),
      'device': 'fixture',
    });
    await enqueuePendingReview(store: store, api: api, card: testCard(id: 7));
    await controller.syncPending();
    expect(api.applied.single['card_id'], 7);
    expect(await store.outbox(), isEmpty);
    expect(api.flagged.single['card_id'], 7);
    expect((await store.flagOutbox()).single['node_id'], 'a');
  });

  final output = Platform.environment['RECALL_PAGE_CAPTURE'];
  setUpAll(() async {
    if (output == null) return;
    await (FontLoader('packages/house_style/${HsType.family}')
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-Regular.ttf'),
          )
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-SemiBold.ttf'),
          ))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets('explainer choices toggle and wrap at $scale', (tester) async {
      await setup();
      tester.view.physicalSize = Size(scale == 1 ? 360 : 320, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const key = Key('screen');
      final page = ConceptPage(
        nodeId: 'a',
        title: 'Invented topic',
        bodyHtml: '',
        updatedAt: DateTime.utc(2026),
      );
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildHouseTheme(),
          home: MediaQuery(
            data: MediaQueryData(
              textScaler: TextScaler.linear(scale),
              size: tester.view.physicalSize,
            ),
            child: PrimerFeedbackScope(
              controller: controller,
              child: RepaintBoundary(
                key: key,
                child: PrimerScreen(page: page, conceptNodes: const []),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> capture(String state) async {
        if (output != null) {
          await expectLater(
            find.byKey(key),
            matchesGoldenFile(Uri.file('$output/phone-$scale-$state.png')),
          );
        }
      }

      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await capture('empty');
      for (final label in ['Helpful', 'Confusing', 'Wrong', 'Too long']) {
        if (label != 'Helpful') {
          await tap('Flag');
          if (label == 'Confusing') await capture('options');
        }
        await tap(label);
        expect(
          await controller.pageFeedback('a'),
          label.toLowerCase().replaceAll(' ', '_'),
        );
        await capture(label.toLowerCase().replaceAll(' ', '-'));
        await tap(label);
        expect(await controller.pageFeedback('a'), isNull);
      }
      api.receipt = 'wrong';
      api.online = true;
      await tap('Helpful');
      expect(find.text('Wrong'), findsOneWidget);
      expect(controller.currentPageFeedback('a'), 'wrong');
      api.receipt = null;
      await tap('Wrong');
      expect(api.rows[('one', 'a')], isNull);
      expect(find.text('Flag'), findsOneWidget);
    });
  }
}
