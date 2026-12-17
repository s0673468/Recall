import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/domain/study_pace.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

import 'support/recall_test_harness.dart';

// Study's today line adds "about N min" from his own recent time per card:
// the middle value of the last two weeks of timed reviews, ignoring pauses,
// and nothing at all while there is too little history to say.
void main() {
  final now = DateTime(2026, 12, 17, 9);

  List<ReviewLogEntry> timed(
    List<int> millis, {
    Duration ago = const Duration(hours: 1),
  }) => [
    for (final (i, ms) in millis.indexed)
      ReviewLogEntry(
        id: i + 1,
        cardId: i + 1,
        at: now.subtract(ago),
        rating: 3,
        elapsedMs: ms,
      ),
  ];

  group('StudyPace', () {
    test('takes the middle time per card and ignores pauses', () {
      final reviews = timed([
        for (var i = 0; i < 19; i++) 10000,
        20000,
        // Walked away: the phone records up to five minutes, the web more.
        for (var i = 0; i < 15; i++) 300000,
      ]);
      // Twenty timed cards remain once the pauses are gone: the median of
      // nineteen 10 s cards and one 20 s card is 10 s.
      expect(StudyPace.perCard(reviews, now: now), const Duration(seconds: 10));
    });

    test('an even count averages the two middle times', () {
      final reviews = timed([
        for (var i = 0; i < 10; i++) 6000,
        for (var i = 0; i < 10; i++) 12000,
      ]);
      expect(StudyPace.perCard(reviews, now: now), const Duration(seconds: 9));
    });

    test('too little history gives no estimate rather than a guess', () {
      expect(StudyPace.perCard(timed(List.filled(19, 8000)), now: now), isNull);
      // Old rows without a time, zero times and rows older than two weeks
      // do not count towards the twenty.
      final mixed = [
        ...timed(List.filled(10, 8000)),
        ...timed(List.filled(10, 8000), ago: const Duration(days: 15)),
        ...timed(List.filled(5, 0)),
        for (var i = 0; i < 5; i++)
          ReviewLogEntry(at: now, rating: 3, elapsedMs: null),
      ];
      expect(StudyPace.perCard(mixed, now: now), isNull);
      expect(StudyPace.perCard(const [], now: now), isNull);
    });

    test('says the time left in plain words', () {
      const pace = Duration(seconds: 18);
      expect(StudyPace.minutesLeft(20, pace), 'about 6 min');
      expect(StudyPace.minutesLeft(1, pace), 'about 1 min');
      expect(StudyPace.minutesLeft(200, pace), 'about 1 h');
      expect(StudyPace.minutesLeft(230, pace), 'about 1 h 10 min');
      expect(StudyPace.minutesLeft(0, pace), isNull);
      expect(StudyPace.minutesLeft(20, null), isNull);
    });

    test('zero and missing times are left out, not counted as fast cards', () {
      List<ReviewLogEntry> untimed(int count) => [
        for (var i = 0; i < count; i++)
          ReviewLogEntry(at: now, rating: 3, elapsedMs: null),
      ];
      expect(
        StudyPace.perCard([
          ...timed(List.filled(20, 8000)),
          ...timed(List.filled(30, 0)),
          ...untimed(30),
        ], now: now),
        const Duration(seconds: 8),
      );
      expect(
        StudyPace.perCard([
          ...timed(List.filled(19, 8000)),
          ...timed(List.filled(10, 0)),
          ...untimed(10),
        ], now: now),
        isNull,
      );
    });

    test('a card of exactly two minutes counts and one just over is a '
        'pause', () {
      expect(
        StudyPace.perCard(timed(List.filled(20, 120000)), now: now),
        const Duration(minutes: 2),
      );
      expect(
        StudyPace.perCard(timed(List.filled(20, 120001)), now: now),
        isNull,
      );
      expect(
        StudyPace.perCard(
          timed([...List.filled(10, 120000), ...List.filled(10, 120001)]),
          now: now,
        ),
        isNull,
      );
    });

    test('the label switches from minutes to hours at 59.5 minutes', () {
      expect(
        StudyPace.minutesLeft(1, const Duration(milliseconds: 3564000)),
        'about 59 min',
      );
      expect(
        StudyPace.minutesLeft(1, const Duration(milliseconds: 3569400)),
        'about 59 min',
      );
      expect(
        StudyPace.minutesLeft(1, const Duration(milliseconds: 3570000)),
        'about 1 h',
      );
      expect(
        StudyPace.minutesLeft(119, const Duration(seconds: 30)),
        'about 1 h',
      );
    });
  });

  test('the review read asks for and keeps the time on screen', () async {
    Uri? asked;
    final client = SupabaseClient(
      'https://example.supabase.co',
      'anon-key',
      httpClient: MockClient((request) async {
        asked ??= request.url;
        final rows = asked == request.url
            ? [
                {
                  'id': 1,
                  'card_id': 2,
                  'rating_at': '2026-12-16T12:00:00Z',
                  'rating': 3,
                  'elapsed_ms': 7400,
                },
                {
                  'id': 2,
                  'card_id': 3,
                  'rating_at': '2026-12-16T12:01:00Z',
                  'rating': 3,
                  'elapsed_ms': null,
                },
              ]
            : const <Map<String, dynamic>>[];
        return http.Response(
          jsonEncode(rows),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(client.dispose);
    final reviews = await RecallApi(client).fetchReviewLog(days: 14);
    expect(asked!.queryParameters['select'], contains('elapsed_ms'));
    expect(reviews.map((r) => r.elapsedMs), [7400, null]);
  });

  group('Study today line', () {
    void phone(WidgetTester tester) {
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Future<ReviewController> pump(
      WidgetTester tester,
      List<ReviewLogEntry> history,
    ) async {
      SharedPreferences.setMockInitialValues({});
      phone(tester);
      final api = FakeRecallApi([
        for (var id = 1; id <= 20; id++) testCard(id: id),
      ])..reviewLog = history;
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: LocalReviewStore(),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(body: StudyScreen(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    testWidgets('adds about N min from his own recent pace', (tester) async {
      final recent = DateTime.now().subtract(const Duration(hours: 2));
      final controller = await pump(tester, [
        for (var i = 0; i < 30; i++)
          ReviewLogEntry(
            id: i + 1,
            cardId: 100 + i,
            at: recent,
            rating: 3,
            elapsedMs: 18000,
          ),
      ]);
      final due = controller.state.dueRemaining;
      final fresh = controller.state.newRemaining;
      final left = StudyPace.minutesLeft(
        due + fresh,
        const Duration(seconds: 18),
      );
      expect(left, isNotNull);
      expect(find.text('$due due · $fresh new · $left'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows nothing extra without enough timed history', (
      tester,
    ) async {
      final recent = DateTime.now().subtract(const Duration(hours: 2));
      final controller = await pump(tester, [
        for (var i = 0; i < 5; i++)
          ReviewLogEntry(
            id: i + 1,
            cardId: 100 + i,
            at: recent,
            rating: 3,
            elapsedMs: 18000,
          ),
      ]);
      final due = controller.state.dueRemaining;
      final fresh = controller.state.newRemaining;
      expect(find.text('$due due · $fresh new'), findsOneWidget);
      expect(find.textContaining(' · about '), findsNothing);
    });

    testWidgets("one account's pace never shows for the next account", (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      phone(tester);
      final recent = DateTime.now().subtract(const Duration(hours: 2));
      final api =
          _TwoAccountsApi([for (var id = 1; id <= 20; id++) testCard(id: id)])
            ..historyByOwner['owner-a'] = [
              for (var i = 0; i < 30; i++)
                ReviewLogEntry(
                  id: i + 1,
                  cardId: 100 + i,
                  at: recent,
                  rating: 3,
                  elapsedMs: 18000,
                ),
            ];
      final store = LocalReviewStore();
      // Built outside the test clock so its auth listener runs in real time.
      final controller = (await tester.runAsync(
        () async => ReviewController(
          api: api,
          engine: FsrsEngine(),
          store: store,
          beforeSessionLoad: () => store.activateOwner(api.currentUser!.id),
          afterSignOut: store.releaseOwner,
        ),
      ))!;
      addTearDown(controller.dispose);

      await tester.runAsync(() async {
        // B studies once online, so the phone keeps B's queue for later.
        api.signInAs('owner-b');
        await _until(
          () =>
              store.isActiveOwner('owner-b') &&
              !controller.state.loading &&
              controller.state.current != null,
        );
        expect(controller.studyPace, isNull);
        // A has plenty of timed history: A gets an estimate.
        api.signInAs('owner-a');
        await _until(
          () =>
              store.isActiveOwner('owner-a') &&
              !controller.state.loading &&
              controller.studyPace != null,
        );
        expect(controller.studyPace, const Duration(seconds: 18));
        // Back to B with no connection: B's saved queue shows, A's pace not.
        api.offline.add('owner-b');
        api.signInAs('owner-b');
        await _until(
          () =>
              store.isActiveOwner('owner-b') &&
              !controller.state.loading &&
              controller.state.offline &&
              controller.state.current != null,
        );
      });
      expect(controller.studyPace, isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          home: Scaffold(body: StudyScreen(controller: controller)),
        ),
      );
      await tester.pump();
      final due = controller.state.dueRemaining;
      final fresh = controller.state.newRemaining;
      expect(find.text('$due due · $fresh new'), findsOneWidget);
      expect(find.textContaining(' · about '), findsNothing);
    });
  });
}

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Invented account switch did not settle');
}

/// Two invented accounts on one fake server, each with its own review
/// history. An account in [offline] cannot reach the server at all.
class _TwoAccountsApi extends FakeRecallApi {
  _TwoAccountsApi(super.queue);

  final _authStates = StreamController<AuthState>.broadcast();
  final Map<String, List<ReviewLogEntry>> historyByOwner = {};
  final Set<String> offline = {};

  @override
  Stream<AuthState> get onAuthStateChange => _authStates.stream;

  void signInAs(String ownerId) {
    user = testUser(ownerId);
    _authStates.add(const AuthState(AuthChangeEvent.signedIn, null));
  }

  bool get _offline => offline.contains(user?.id);

  @override
  Future<List<ReviewCard>> fetchQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    int newLimit = 20,
    NewOrder order = NewOrder.oldestFirst,
    Set<int> excludeCardIds = const {},
  }) async {
    if (_offline) throw StateError('offline');
    return super.fetchQueue(
      deckId: deckId,
      includedDeckIds: includedDeckIds,
      newLimit: newLimit,
      order: order,
      excludeCardIds: excludeCardIds,
    );
  }

  @override
  Future<List<ReviewLogEntry>> fetchReviewLog({int days = 190}) async {
    if (_offline) throw StateError('offline');
    return historyByOwner[user?.id] ?? const [];
  }
}
