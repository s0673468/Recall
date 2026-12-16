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
import 'package:health_anki_flutter/features/review/data/models.dart';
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
  _Api() : super([]) {
    user = account('one');
  }
  bool online = false;
  final stored = <(String, String), PageFeedback>{};
  final deliveries = <String>[];
  Map<(String, String), String?> get rows =>
      stored.map((key, row) => MapEntry(key, row.reason));
  @override
  Future<PageFeedback?> pageFeedback(String owner, String node) async {
    if (!online) throw StateError('offline');
    return stored[(owner, node)];
  }

  @override
  Future<PageFeedback> savePageFeedback(
    String owner,
    Map<String, dynamic> entry,
  ) async {
    if (!online) throw StateError('offline');
    expect(owner, user!.id);
    deliveries.add(entry['client_id'] as String);
    final key = (owner, entry['node_id'] as String);
    final previous = stored[key];
    final stamp = DateTime.parse(entry['changed_at'] as String);
    if (previous != null && !stamp.isAfter(previous.changedAt)) return previous;
    return stored[key] = (
      reason: entry['page_reason'] as String?,
      changedAt: stamp,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late LocalReviewStore store;
  late ReviewController controller;
  var now = DateTime.utc(2036);
  Future<void> setup() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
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

  test(
    'offline choices survive reopening, stay isolated, sync and clear before sign-out',
    () async {
      await setup();
      await controller.savePageFeedback('a', 'wrong');
      await controller.savePageFeedback('b', 'helpful');
      await controller.savePageFeedback('b', null);
      await expectLater(
        controller.signOut(),
        throwsA(isA<PendingSyncException>()),
      );
      expect((await store.flagOutbox()).length, 3);
      final reopened = LocalReviewStore();
      await reopened.activateOwner('one');
      expect((await reopened.flagOutbox()).first['page_reason'], 'wrong');
      expect(await controller.pageFeedback('b'), isNull);
      api.user = account('two');
      await store.activateOwner('two');
      api.online = true;
      await controller.syncPending();
      expect(api.rows, isEmpty);
      expect(await controller.pageFeedback('a'), isNull);
      await controller.savePageFeedback('a', 'confusing');
      await controller.syncPending();
      api.user = account('one');
      await store.activateOwner('one');
      await controller.syncPending();
      expect(api.rows, {
        ('one', 'a'): 'wrong',
        ('one', 'b'): null,
        ('two', 'a'): 'confusing',
      });
      expect(await store.flagOutbox(), isEmpty);
      expect(api.flagged, isEmpty);
      api.online = false;
      expect(await controller.pageFeedback('a'), 'wrong');
      await controller.signOut();
      expect(api.signedOut, isTrue);
      expect(await controller.pageFeedback('a'), isNull);
    },
  );

  test(
    'a corrected clock advances past saved, cleared and pending feedback',
    () async {
      await setup();
      now = DateTime.utc(2036);
      api.online = true;
      await controller.savePageFeedback('a', 'helpful');
      final fast = api.stored[('one', 'a')]!.changedAt;
      now = DateTime.utc(2026);
      await controller.savePageFeedback('a', null);
      final cleared = api.stored[('one', 'a')]!;
      expect(cleared.reason, isNull);
      expect(cleared.changedAt.isAfter(fast), isTrue);
      api.online = false;
      final reopened = ReviewController(
        api: api,
        store: store,
        engine: FsrsEngine(),
        clock: () => now,
      );
      addTearDown(reopened.dispose);
      await reopened.savePageFeedback('a', 'wrong');
      await reopened.savePageFeedback('a', null);
      final stamps = (await store.flagOutbox())
          .map((e) => DateTime.parse(e['changed_at'] as String))
          .toList();
      expect(stamps.first.isAfter(cleared.changedAt), isTrue);
      expect(stamps.last.isAfter(stamps.first), isTrue);
      api.online = true;
      await reopened.syncPending();
      expect(api.stored[('one', 'a')], (reason: null, changedAt: stamps.last));
      expect(api.deliveries.toSet(), hasLength(4));
      expect(api.deliveries, hasLength(4));
    },
  );

  test(
    'delayed replay respects a newer server choice and repairs the offline cache',
    () async {
      await setup();
      now = DateTime.utc(2026);
      await controller.savePageFeedback('a', 'helpful');
      api.stored[('one', 'a')] = (
        reason: 'wrong',
        changedAt: DateTime.utc(2036),
      );
      api.online = true;
      await controller.syncPending();
      expect(controller.currentPageFeedback('a'), 'wrong');
      expect(await store.flagOutbox(), isEmpty);
      api.online = false;
      expect(await controller.pageFeedback('a'), 'wrong');
    },
  );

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
    await controller.syncPending();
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
      api.stored[('one', 'a')] = (
        reason: 'wrong',
        changedAt: DateTime.utc(2099),
      );
      api.online = true;
      await tap('Helpful');
      expect(find.text('Wrong'), findsOneWidget);
      expect(controller.currentPageFeedback('a'), 'wrong');
      await tap('Wrong');
      expect(api.rows[('one', 'a')], isNull);
      expect(find.text('Flag'), findsOneWidget);
    });
  }
}
