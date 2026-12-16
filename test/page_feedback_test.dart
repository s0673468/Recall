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
  _Api() : super([]) {
    user = account('one');
  }
  bool online = false;
  final rows = <(String, String), String?>{};
  @override
  Future<String?> pageFeedback(String owner, String node) async {
    if (!online) throw StateError('offline');
    return rows[(owner, node)];
  }

  @override
  Future<void> savePageFeedback(
    String owner,
    Map<String, dynamic> entry,
  ) async {
    if (!online) throw StateError('offline');
    expect(owner, user!.id);
    rows[(owner, entry['node_id'] as String)] = entry['page_reason'] as String?;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late LocalReviewStore store;
  late ReviewController controller;
  Future<void> setup() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    store = LocalReviewStore();
    await store.activateOwner('one');
    controller = ReviewController(api: api, store: store, engine: FsrsEngine());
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
    });
  }
}
