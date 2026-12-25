import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthChangeEvent, AuthState;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/stats_service.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/recall_read_cache.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/card_page_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/read_screen.dart';
import 'package:health_anki_flutter/navigation/app_shell.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

class _UnreadableCards extends LocalReviewStore {
  bool readable = false;

  @override
  Future<List<String>> searchSnapshots(String ownerId) => readable
      ? super.searchSnapshots(ownerId)
      : throw StateError('unreadable');
}

void main() {
  // The former single recall_test.dart initialized the test binding for every
  // test, because it also declared testWidgets. Keep that environment.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadStudyFonts);

  group('Read', () {
    const vectors = ConceptNodeInfo(
      nodeId: 'm00-vectors',
      title: 'Vector geometry',
      module: 'Linear algebra',
    );
    const attention = ConceptNodeInfo(
      nodeId: 'm01-attention',
      title: 'Attention',
      module: 'Language models',
    );
    const chat = ConceptNodeInfo(
      nodeId: 'chat-2026-w40-entropy',
      title: 'Entropy, from your chats',
      module: 'From your chats',
    );
    // With nothing to reread, Read lies open at another explainer every day.
    // On this day that is Attention, so Vector geometry is only in its chapter.
    final now = DateTime.utc(2026, 12, 24, 15);
    ConceptPage page(ConceptNodeInfo node, {String? body, DateTime? at}) =>
        ConceptPage(
          nodeId: node.nodeId,
          title: node.title,
          bodyHtml: body ?? '<p>About ${node.title}.</p>',
          updatedAt: at ?? DateTime.utc(2026, 7, 29),
        );
    FakeRecallApi library({List<ConceptPage> extra = const []}) =>
        FakeRecallApi([testCard()])
          ..conceptNodes = const [vectors, attention, chat]
          ..conceptPages = [page(vectors), page(attention), ...extra];

    final search = find.byKey(const Key('recall_primer_search'));
    Finder row(ConceptNodeInfo node) =>
        find.byKey(ValueKey('recall_primer_row_${node.nodeId}'));
    Finder inContents(ConceptNodeInfo node) =>
        find.byKey(ValueKey('recall_contents_${node.nodeId}'));
    Finder chapter(String name) => find.byKey(ValueKey('recall_chapter_$name'));

    Future<LocalReviewStore> open(
      WidgetTester tester,
      FakeRecallApi api, {
      Size size = const Size(390, 844),
      double scale = 1,
      List<String> reread = const [],
      GlobalKey<ReadScreenState>? key,
    }) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = LocalReviewStore();
      if (reread.isNotEmpty) await store.enqueueRemediation(reread);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: scale,
            maxScaleFactor: scale,
            child: child!,
          ),
          home: Scaffold(
            body: ReadScreen(
              key: key,
              api: api,
              store: store,
              clock: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return store;
    }

    /// Cards are read on another thread, so real time has to pass.
    Future<void> type(WidgetTester tester, String words) async {
      await tester.enterText(search, words);
      for (var i = 0; i < 10; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
    }

    testWidgets('a chapter opens in place and shows its explainers', (
      tester,
    ) async {
      await open(tester, library(extra: [page(chat)]));
      expect(inContents(attention), findsNothing);

      await tester.tap(chapter('Language models'));
      await tester.pumpAndSettle();
      expect(inContents(attention), findsOneWidget);
      expect(inContents(vectors), findsNothing);

      await tester.tap(inContents(attention));
      await tester.pumpAndSettle();
      expect(
        tester.widget<PrimerScreen>(find.byType(PrimerScreen)).page.nodeId,
        attention.nodeId,
      );
      await tester.tap(find.byKey(const Key('recall_page_back')));
      await tester.pumpAndSettle();
      // Still open where he left it.
      expect(inContents(attention), findsOneWidget);
      await tester.tap(chapter('Language models'));
      await tester.pumpAndSettle();
      expect(inContents(attention), findsNothing);
    });

    testWidgets('chapters are in order, chats after the course', (
      tester,
    ) async {
      const loose = ConceptNodeInfo(nodeId: 'x', title: 'Loose', module: '');
      await open(tester, library(extra: [page(chat), page(loose)]));
      final tops = [
        for (final name in [
          'Language models',
          'Linear algebra',
          'From your chats',
          'Everything else',
        ])
          tester.getTopLeft(chapter(name)).dy,
      ];
      expect(tops, [...tops]..sort());
      expect(tops.toSet(), hasLength(4));
    });

    testWidgets('a topic opened from search leaves no keyboard behind', (
      tester,
    ) async {
      await open(tester, library());
      await tester.tap(search);
      await type(tester, 'atten');
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(row(attention));
      await tester.pumpAndSettle();
      expect(find.byType(PrimerScreen), findsOneWidget);
      await tester.tap(find.byKey(const Key('recall_page_back')));
      await tester.pumpAndSettle();
      expect(find.byType(PrimerScreen), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.widget<TextField>(search).controller!.text, 'atten');
    });

    testWidgets('search finds titles first, then whole chapters', (
      tester,
    ) async {
      const linear = ConceptNodeInfo(
        nodeId: 'm03-linear',
        title: 'Linear layers',
        module: 'Networks',
      );
      final api = library(extra: [page(linear)])
        ..conceptNodes = const [vectors, attention, chat, linear];
      await open(tester, api);
      await type(tester, 'LINEAR');
      // "Linear layers" by its title, "Vector geometry" by its chapter.
      expect(row(linear), findsOneWidget);
      expect(row(vectors), findsOneWidget);
      expect(row(attention), findsNothing);
      expect(
        tester.getTopLeft(row(linear)).dy,
        lessThan(tester.getTopLeft(row(vectors)).dy),
      );
      expect(chapter('Linear algebra'), findsNothing);

      await tester.tap(find.byTooltip('Clear'));
      await tester.pumpAndSettle();
      expect(row(linear), findsNothing);
      expect(chapter('Linear algebra'), findsOneWidget);
      expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    });

    testWidgets('spaces alone are not a search, and nothing found says so', (
      tester,
    ) async {
      await open(tester, library());
      await type(tester, '   ');
      expect(chapter('Linear algebra'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      await type(tester, 'no such thing');
      expect(find.text('Nothing with those words.'), findsOneWidget);
    });

    testWidgets('today’s topics come first, once each', (tester) async {
      final api = library()
        ..reviewLog = [
          ReviewLogEntry(guid: 'g1', at: now, rating: 3),
          ReviewLogEntry(guid: 'g2', at: now, rating: 3),
        ]
        ..noteTags = const {
          'g1': 'node::m00-vectors',
          'g2': 'node::m01-attention',
        };
      await open(tester, api, reread: [vectors.nodeId]);
      // Missed today, so it asks to be read again and isn't repeated below.
      expect(row(vectors), findsOneWidget);
      expect(row(attention), findsOneWidget);
      final [reread, missed, lately, seen] = [
        for (final finder in [
          find.text('Reread'),
          row(vectors),
          find.text('Lately'),
          row(attention),
        ])
          tester.getTopLeft(finder).dy,
      ];
      expect(reread, lessThan(missed));
      expect(missed, lessThan(lately));
      expect(lately, lessThan(seen));
    });

    testWidgets('a topic from days ago waits in its chapter', (tester) async {
      final api = library()
        ..reviewLog = [
          ReviewLogEntry(
            guid: 'g1',
            at: now.subtract(const Duration(days: 3)),
            rating: 3,
          ),
        ]
        ..noteTags = const {'g1': 'node::m00-vectors'};
      await open(tester, api);
      expect(row(vectors), findsNothing);
      expect(find.text('Lately'), findsNothing);
    });

    testWidgets('opening a reread page takes it off the list', (tester) async {
      final store = await open(tester, library(), reread: [vectors.nodeId]);
      await tester.tap(row(vectors));
      await tester.pumpAndSettle();
      expect(find.byType(PrimerScreen), findsOneWidget);
      expect(await store.remediationQueue(), isEmpty);
      await tester.tap(find.byKey(const Key('recall_page_back')));
      await tester.pumpAndSettle();
      expect(find.text('Reread'), findsNothing);
      expect(row(vectors), findsNothing);
    });

    testWidgets('new pages from his chats have their own place', (
      tester,
    ) async {
      await open(tester, library(extra: [page(chat, at: now.toUtc())]));
      expect(row(chat), findsOneWidget);
      expect(find.text('From your chats'), findsNWidgets(2)); // and a chapter
    });

    testWidgets('a chat topic he just had is there once', (tester) async {
      final api = library(extra: [page(chat, at: now.toUtc())])
        ..reviewLog = [ReviewLogEntry(guid: 'g1', at: now, rating: 3)]
        ..noteTags = {'g1': 'node::${chat.nodeId}'};
      await open(tester, api);
      expect(row(chat), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an explainer leads to the next, and Back to the list', (
      tester,
    ) async {
      await open(tester, library(), reread: [attention.nodeId]);
      await tester.tap(row(attention));
      await tester.pumpAndSettle();
      final next = find.byKey(const Key('recall_primer_next'));
      await tester.ensureVisible(next);
      await tester.pumpAndSettle();
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(
        tester.widget<PrimerScreen>(find.byType(PrimerScreen)).page.nodeId,
        vectors.nodeId,
      );
      await tester.tap(find.byKey(const Key('recall_page_back')));
      await tester.pumpAndSettle();
      expect(find.byType(PrimerScreen), findsNothing);
      expect(search, findsOneWidget);
    });

    testWidgets('beside the card, an explainer reopens where he stopped', (
      tester,
    ) async {
      final long = [for (var i = 0; i < 60; i++) '<p>Line $i.</p>'].join('\n');
      final shown = ValueNotifier<ConceptNodeInfo?>(null);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: shown,
              builder: (context, node, _) => node == null
                  ? const SizedBox.shrink()
                  : PrimerContent(
                      page: page(node, body: long),
                      conceptNodes: const [vectors, attention],
                      facing: true,
                    ),
            ),
          ),
        ),
      );
      ScrollPosition position() =>
          tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      Future<void> show(ConceptNodeInfo? node) async {
        shown.value = node;
        await tester.pumpAndSettle();
      }

      await show(vectors);
      position().jumpTo(420);
      await tester.pumpAndSettle();
      await show(null);
      await show(attention);
      expect(position().pixels, 0);
      position().jumpTo(180);
      await tester.pumpAndSettle();
      await show(vectors);
      expect(position().pixels, 420);
      await show(attention);
      expect(position().pixels, 180);
    });

    testWidgets('search also finds saved cards, for this account only', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = library()
        ..user = testUser('first')
        ..queue.add(
          testCard(id: 9, front: 'Why divide by √d?', back: 'Steady scores'),
        );
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      addTearDown(controller.dispose);
      await controller.store.activateOwner('first');
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Scaffold(
            body: ReadScreen(
              api: api,
              store: controller.store,
              controller: controller,
              clock: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final hit = find.byKey(const ValueKey('recall_card_hit_9'));
      // Found by a word on the back; the front is what he recognises.
      await type(tester, 'steady');
      expect(hit, findsOneWidget);
      expect(find.text('Cards'), findsOneWidget);
      await tester.tap(hit);
      await tester.pumpAndSettle();
      expect(find.byType(CardPageScreen), findsOneWidget);
      await tester.tap(find.byKey(const Key('recall_page_back')));
      await tester.pumpAndSettle();

      // A card he has just rated leaves the queue, not the search.
      while (controller.state.current != null) {
        controller.flip();
        await controller.rate(Rating.easy);
      }
      await tester.pumpAndSettle();
      await type(tester, 'stead');
      expect(hit, findsOneWidget);

      // Someone else signs in: nothing of the first account is shown or opens.
      await controller.store.activateOwner('second');
      api.user = testUser('second');
      await type(tester, 'steady');
      expect(hit, findsNothing);
      expect(find.text('Nothing with those words.'), findsOneWidget);
    });

    testWidgets('a search on screen outlives a refresh of the cards', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final api = library()
        ..user = testUser('first')
        ..queue.add(
          testCard(id: 9, front: 'Why divide by √d?', back: 'Steady scores'),
        );
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      addTearDown(controller.dispose);
      await controller.store.activateOwner('first');
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Scaffold(
            body: ReadScreen(
              api: api,
              store: controller.store,
              controller: controller,
              clock: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await type(tester, 'fresh');
      expect(find.text('Nothing with those words.'), findsOneWidget);

      // The new card is found without touching a letter.
      api.queue.add(testCard(id: 10, front: 'Fresh?', back: 'Yes'));
      await controller.refresh();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('recall_card_hit_10')), findsOneWidget);
    });

    testWidgets('cards that can’t be read are not called missing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final api = library()..user = testUser('first');
      final store = _UnreadableCards();
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
      );
      addTearDown(controller.dispose);
      await store.activateOwner('first');
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Scaffold(
            body: ReadScreen(
              api: api,
              store: store,
              controller: controller,
              clock: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await type(tester, 'zebra');
      expect(find.text('Nothing with those words.'), findsNothing);
      expect(find.textContaining('couldn’t be searched'), findsOneWidget);

      store.readable = true;
      await type(tester, 'zebras');
      expect(find.text('Nothing with those words.'), findsOneWidget);
    });

    testWidgets('a failed refresh keeps the page and what he typed', (
      tester,
    ) async {
      final api = library();
      final key = GlobalKey<ReadScreenState>();
      await open(tester, api, key: key);
      await type(tester, 'Vector');
      api.failPages = true;
      unawaited(key.currentState!.reload(refresh: true));
      await tester.pumpAndSettle();
      expect(row(vectors), findsOneWidget);
      expect(tester.widget<TextField>(search).controller!.text, 'Vector');
      expect(find.byKey(const Key('recall_read_retry')), findsNothing);
    });

    testWidgets('a first load that fails says so and tries again', (
      tester,
    ) async {
      final api = library()..failPages = true;
      await open(tester, api);
      expect(find.text('Couldn’t load the explainers.'), findsOneWidget);
      api.failPages = false;
      await tester.tap(find.byKey(const Key('recall_read_retry')));
      await tester.pumpAndSettle();
      expect(chapter('Linear algebra'), findsOneWidget);
      expect(find.text('Couldn’t load the explainers.'), findsNothing);
    });

    testWidgets('an empty library is plain about it', (tester) async {
      await open(tester, library()..conceptPages = const []);
      expect(find.text('Nothing to read yet.'), findsOneWidget);
    });

    for (final (size, scale) in const [
      (Size(390, 844), 1.0),
      (Size(320, 780), 2.0),
      (Size(720, 780), 1.3),
      (Size(1280, 720), 1.0),
    ]) {
      testWidgets(
        'everything fits and can be hit at ${size.width.toInt()}dp ${scale}x',
        (tester) async {
          const wordy = ConceptNodeInfo(
            nodeId: 'wordy',
            title: 'A long title about generalization across unfamiliar data',
            module: 'Training',
          );
          final api = library(extra: [page(wordy)])
            ..conceptNodes = const [vectors, attention, wordy];
          await open(tester, api, size: size, scale: scale);
          expect(tester.takeException(), isNull);
          for (final name in ['Linear algebra', 'Training']) {
            await tester.ensureVisible(chapter(name));
            await tester.pumpAndSettle();
            expect(
              tester.getSize(chapter(name)).height,
              greaterThanOrEqualTo(48),
            );
          }
          await tester.tap(chapter('Training'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(inContents(wordy));
          await tester.pumpAndSettle();
          expect(inContents(wordy).hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('unfolding keeps what he typed in the search', (tester) async {
      await open(tester, library(), size: const Size(411, 960));
      await tester.enterText(search, 'att');
      await tester.pumpAndSettle();
      for (final size in const [Size(790, 884), Size(884, 790)]) {
        tester.view.physicalSize = size * tester.view.devicePixelRatio;
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(search).controller!.text, 'att');
        expect(find.text('Topics'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('typing in the search never reaches the card', (tester) async {
      final api = library();
      SharedPreferences.setMockInitialValues({});
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      final prefs = RecallPrefsController(api: api);
      addTearDown(controller.dispose);
      addTearDown(prefs.dispose);
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: AppShell(
            controller: controller,
            api: api,
            prefs: prefs,
            linkSource: SilentLinkSource(),
            nativeIos: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();
      await tester.tap(search);
      await tester.pumpAndSettle();
      for (final key in [
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.keyZ,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.pumpAndSettle();
      expect(controller.state.showBack, isFalse);
      expect(controller.state.reviewedThisSession, 0);
      expect(api.applied, isEmpty);

      // Back in Study the same keys work at once, without a touch first.
      await tester.tap(find.text('Study'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(controller.state.showBack, isTrue);
    });
  });

  test(
    'failed library refresh retains last success, retries and respects sign-out',
    () async {
      final api = FakeRecallApi(const []);
      final cache = RecallReadCache.of(api);
      final service = StatsService(api);
      api.conceptPages = [
        ConceptPage(
          nodeId: 'a',
          title: 'A',
          bodyHtml: 'Read',
          updatedAt: DateTime.utc(2026),
        ),
      ];
      final pages = await service.loadConceptPages();
      api.failPages = true;
      expect(await service.loadConceptPages(refresh: true), same(pages));
      expect(await service.loadConceptPages(), same(pages));
      expect(api.conceptPageReads, 3);
      api.failPages = false;
      api.conceptPages = [];
      expect(await service.loadConceptPages(), isEmpty);
      api.failPages = true;
      expect(await service.loadConceptPages(refresh: true), isEmpty);
      cache.clear();
      await expectLater(service.loadConceptPages(), throwsStateError);
    },
  );

  group('Shared read cache', () {
    Future<ReviewController> pumpShell(
      WidgetTester tester,
      FakeRecallApi api, {
      Duration sendsAfter = Duration.zero,
    }) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
        reviewSyncDelay: sendsAfter,
      );
      final prefs = RecallPrefsController(api: api);
      addTearDown(controller.dispose);
      addTearDown(prefs.dispose);
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          home: AppShell(
            controller: controller,
            api: api,
            prefs: prefs,
            linkSource: SilentLinkSource(),
            nativeIos: false,
            nativeAndroid: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    Future<void> openTab(WidgetTester tester, String label) async {
      await tester.tap(find.text(label).hitTestable());
      await tester.pumpAndSettle();
    }

    int longLogReads(FakeRecallApi api) => api.reviewLogReads
        .where((days) => days == StatsService.reviewLogDays)
        .length;

    testWidgets(
      'what he just missed is there at once, and nothing moves after',
      (tester) async {
        ConceptPage page(String id) => ConceptPage(
          nodeId: id,
          title: 'About $id',
          bodyHtml: '<p>$id</p>',
          updatedAt: DateTime.utc(2026, 7, 29),
        );
        final api =
            FakeRecallApi([
                testCard(
                  tags: 'node::missed',
                  state: 2,
                  reps: 3,
                  stability: 10,
                  difficulty: 5,
                  due: DateTime.now().subtract(const Duration(days: 1)),
                  lastReview: DateTime.now().subtract(const Duration(days: 9)),
                ),
                testCard(id: 2, tags: 'node::known'),
                testCard(id: 3),
              ])
              ..conceptNodes = const [
                ConceptNodeInfo(nodeId: 'missed', title: 'M', module: 'A'),
                ConceptNodeInfo(nodeId: 'known', title: 'K', module: 'A'),
                ConceptNodeInfo(nodeId: 'other', title: 'O', module: 'A'),
              ]
              ..conceptPages = [page('known'), page('missed'), page('other')]
              ..noteTags = const {'g9': 'node::other'}
              ..reviewLog = [
                ReviewLogEntry(
                  at: DateTime.now().subtract(const Duration(hours: 1)),
                  rating: 3,
                  guid: 'g9',
                ),
              ];
        await pumpShell(tester, api);
        for (final rating in ['Again', 'Good']) {
          await tester.tap(find.text('Show answer'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(rating));
          await tester.pumpAndSettle();
        }
        List<double> tops() => [
          for (final id in ['missed', 'known', 'other'])
            tester.getTopLeft(find.byKey(ValueKey('recall_primer_row_$id'))).dy,
        ];

        await tester.tap(find.text('Read').hitTestable());
        await tester.pump();
        final first = tops();
        expect(first, [...first]..sort());
        expect(
          first.first,
          greaterThan(tester.getTopLeft(find.text('Reread')).dy),
        );
        expect(
          first.first,
          lessThan(tester.getTopLeft(find.text('Lately')).dy),
        );
        await tester.pumpAndSettle();
        expect(tops(), first);
      },
    );

    testWidgets('an unanswered card does not give its topic away', (
      tester,
    ) async {
      final api =
          FakeRecallApi([
              testCard(tags: 'node::first'),
              testCard(id: 2, tags: 'node::second'),
            ])
            ..conceptNodes = const [
              ConceptNodeInfo(nodeId: 'first', title: 'F', module: 'A'),
              ConceptNodeInfo(nodeId: 'second', title: 'S', module: 'A'),
            ]
            ..conceptPages = [
              for (final id in ['first', 'second'])
                ConceptPage(
                  nodeId: id,
                  title: 'About $id',
                  bodyHtml: '<p>$id</p>',
                  updatedAt: DateTime.utc(2026, 7, 29),
                ),
            ];
      final controller = await pumpShell(
        tester,
        api,
        sendsAfter: ReviewController.interactiveReviewSyncDelay,
      );
      await tester.tap(find.text('Show answer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Good'));
      await tester.pumpAndSettle();
      expect(controller.state.current?.id, 2);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(controller.state.current?.id, 1);

      await openTab(tester, 'Read');
      expect(find.byKey(const ValueKey('recall_primer_row_first')), findsOne);
      expect(
        find.byKey(const ValueKey('recall_primer_row_second')),
        findsNothing,
      );
    });

    testWidgets('Stats and Read share one read; revisits reuse it', (
      tester,
    ) async {
      final api = FakeRecallApi([testCard(), testCard(id: 2)]);
      await pumpShell(tester, api);
      // Both tabs mount at startup and load together.
      expect(longLogReads(api), 1);
      expect(api.conceptPageReads, 1);

      await openTab(tester, 'Stats');
      await openTab(tester, 'Read');
      await openTab(tester, 'Study');
      await openTab(tester, 'Stats');
      expect(longLogReads(api), 1);
      expect(api.conceptPageReads, 1);
    });

    testWidgets('a delivered review refreshes the log on the next visit', (
      tester,
    ) async {
      final api = FakeRecallApi([testCard(), testCard(id: 2)]);
      final controller = await pumpShell(tester, api);
      expect(longLogReads(api), 1);

      controller.flip();
      await controller.rate(Rating.good);
      await tester.pumpAndSettle();
      expect(api.applied, hasLength(1));

      await openTab(tester, 'Stats');
      expect(longLogReads(api), 2);
      // Concept metadata does not depend on reviews and stays shared.
      expect(api.conceptPageReads, 1);
      await openTab(tester, 'Read');
      expect(longLogReads(api), 2);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    test('signing out drops the shared reads', () async {
      SharedPreferences.setMockInitialValues({});
      final api = GatedFsrsRecallApi([testCard()]);
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      addTearDown(controller.dispose);
      addTearDown(api.authStates.close);
      final cache = RecallReadCache.of(api);
      var loads = 0;
      Future<int> load() async => ++loads;
      await cache.read('concept_pages', load);
      await cache.read('concept_pages', load);
      expect(loads, 1);

      api.authStates.add(const AuthState(AuthChangeEvent.signedOut, null));
      await Future<void>.delayed(Duration.zero);
      await cache.read('concept_pages', load);
      expect(loads, 2);
    });
  });
}
