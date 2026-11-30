import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/core/background/android_reminder_proof.dart';
import 'package:health_anki_flutter/core/config/recall_config.dart';
import 'package:health_anki_flutter/features/reminders/application/recall_reminder_auth.dart';
import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';

import 'support/recall_acceptance_fixture.dart';
import 'support/recall_test_harness.dart' show FakeRecallApi, testCard;

/// Android's alarm and stored values survive a process kill. Its independent
/// owner proof does not. The Kotlin receiver tests exercise real preferences.
class _Alarm implements StudyReminderPlatform {
  String? storedOwner;
  String? countOwner;
  String? proof;
  int? storedCount;
  bool armed = false;
  Map<String, Object?>? candidate;
  Future<void> Function()? beforeOwnerWrite;
  Future<void> Function()? beforeCountWrite;

  @override
  Future<void> setOwner(String? ownerKey) async {
    await beforeOwnerWrite?.call();
    proof = ownerKey;
    storedOwner = ownerKey;
    countOwner = null;
    storedCount = null;
    candidate = null;
  }

  @override
  Future<void> invalidateCount() async {
    await beforeCountWrite?.call();
    countOwner = null;
    storedCount = null;
    candidate = null;
  }

  void restart() => proof = null;

  String? fire({required bool approved, bool cold = false}) {
    final due = approved ? (cold ? storedCount : count) : null;
    if (!armed || due == 0) return null;
    return due == null ? 'generic' : '$due cards due';
  }

  int? get count => proof != null && proof == storedOwner && proof == countOwner
      ? storedCount
      : null;

  @override
  Future<void> apply(
    StudyReminderSettings settings, {
    required int? dueCount,
    required bool studiedToday,
    DateTime? dueCountUpdatedAt,
    String? ownerKey,
  }) async {
    if (ownerKey != storedOwner) return;
    armed = settings.enabled;
    countOwner = proof == ownerKey ? proof : null;
    storedCount = countOwner == null ? null : dueCount;
    candidate = storedCount == null
        ? null
        : {
            'ownerKey': countOwner,
            'dueCount': storedCount,
            'dueCountUpdatedAt': dueCountUpdatedAt?.millisecondsSinceEpoch,
          };
  }

  @override
  Future<void> cancel() async => armed = false;

  @override
  Future<void> openNotificationSettings() async {}

  @override
  Future<bool> requestPermission() async => true;
}

Session _session(String owner) => Session(
  accessToken: 'synthetic',
  refreshToken: 'synthetic-refresh-$owner',
  tokenType: 'bearer',
  user: User(
    id: owner,
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: '2026-10-23T12:00:00Z',
  ),
);

Future<http.Response> _refresh(http.Client client, Session session) =>
    client.post(
      Uri.parse(
        'https://fixture.invalid/auth/v1/token?grant_type=refresh_token',
      ),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'refresh_token': session.refreshToken}),
    );

class _RefreshApi extends FakeRecallApi {
  final authChanges = StreamController<AuthState>.broadcast(sync: true);

  _RefreshApi(super.queue);

  @override
  Stream<AuthState> get onAuthStateChange => authChanges.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const a = 'synthetic-a';
  const b = 'synthetic-b';
  final now = DateTime.utc(2026, 10, 23, 18);

  setUp(
    () => SharedPreferences.setMockInitialValues({
      'recall_study_reminder_enabled:$a': true,
      'recall_study_reminder_enabled:$b': true,
    }),
  );

  for (final failure in ['offline', 'server error', 'dropped body']) {
    test(
      'an active owner can edit reminders after a $failure refresh',
      () async {
        SharedPreferences.setMockInitialValues({
          'recall_study_reminder_enabled:$a': true,
          'recall_study_reminder_hour:$a': 6,
          'recall_study_reminder_enabled:$b': true,
          'recall_study_reminder_hour:$b': 9,
        });
        final alarm = _Alarm();
        final reminder = StudyReminderController(
          platform: alarm,
          clock: () => now,
        );
        addTearDown(reminder.dispose);
        final session = _session(a)
          ..expiresAt = DateTime.utc(2100).millisecondsSinceEpoch ~/ 1000;
        final auth = RecallReminderAuth(
          reminder: reminder,
          readSession: () => session,
        );
        final refreshStarted = Completer<void>();
        final failRefresh = Completer<void>();
        addTearDown(() {
          if (!failRefresh.isCompleted) failRefresh.complete();
        });
        final client = RecallReminderAuthClient(
          MockClient.streaming((_, _) async {
            refreshStarted.complete();
            Stream<List<int>> droppedBody() async* {
              yield utf8.encode('{');
              await failRefresh.future;
              throw http.ClientException('synthetic interrupted body');
            }

            if (failure == 'dropped body') {
              return http.StreamedResponse(droppedBody(), 200);
            }
            await failRefresh.future;
            if (failure == 'offline') {
              throw http.ClientException('synthetic offline');
            }
            return http.StreamedResponse(Stream.value(utf8.encode('{}')), 503);
          }),
          auth,
        );
        addTearDown(client.close);
        await auth.activateOwner(a);
        await reminder.reconcile(
          ownerId: a,
          dueCount: 12,
          dueCountUpdatedAt: now,
          lastReviewedAt: null,
          reviewActivityKnown: true,
        );
        final candidate = alarm.candidate;
        expect(auth.verifyDelivery(candidate), isTrue);

        final refresh = _refresh(client, session);
        final checkedRefresh = failure == 'server error'
            ? refresh.then((response) => expect(response.statusCode, 503))
            : expectLater(refresh, throwsA(isA<http.ClientException>()));
        await refreshStarted.future;
        expect(auth.canVerify(a), isFalse);
        expect(auth.verifyDelivery(candidate), isFalse);
        expect(reminder.value.enabled, isTrue);
        failRefresh.complete();
        await checkedRefresh;

        expect(auth.canVerify(a), isFalse);
        expect(auth.verifyDelivery(candidate), isFalse);
        expect(reminder.value.enabled, isTrue);
        expect(reminder.value.formattedTime, '06:00');
        expect(await reminder.setEnabled(false), isTrue);
        await reminder.setTime(hour: 7, minute: 15);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('recall_study_reminder_enabled:$a'), isFalse);
        expect(reminder.value.formattedTime, '07:15');
        expect(prefs.getInt('recall_study_reminder_hour:$a'), 7);
        expect(prefs.getInt('recall_study_reminder_hour:$b'), 9);
      },
    );
  }

  test('a failed refresh clears the count used by a cold alarm', () async {
    const config = RecallConfig(
      url: 'https://fixture.invalid',
      anonKey: 'fixture',
    );
    final expiration = DateTime.utc(2100).millisecondsSinceEpoch ~/ 1000;
    final payload = base64Url.encode(
      utf8.encode(jsonEncode({'exp': expiration})),
    );
    final original = _session(
      a,
    ).copyWith(accessToken: 'fixture.$payload.original');
    final renewed = original.copyWith(accessToken: 'fixture.$payload.renewed');
    var current = original;
    final alarm = _Alarm();
    final reminder = StudyReminderController(platform: alarm, clock: () => now);
    addTearDown(reminder.dispose);
    final auth = RecallReminderAuth(
      reminder: reminder,
      readSession: () => current,
    );
    final writer = LocalReviewStore();
    await writer.activateOwner(a);
    await writer.saveSnapshot(
      decks: const [],
      queue: const [],
      globalDueCount: 12,
      globalDueUpdatedAt: now,
    );
    Future<void> reconcile() => reminder.reconcile(
      ownerId: a,
      dueCount: 12,
      dueCountUpdatedAt: now,
      lastReviewedAt: null,
      reviewActivityKnown: true,
    );
    Future<bool> verifyColdAlarm() => verifyAndroidReminderInBackground(
      config: config,
      candidate: alarm.candidate,
      readSession: (_) async => jsonEncode(current.toJson()),
      clock: () => now.add(const Duration(hours: 1)),
    );
    var responds = false;
    final client = RecallReminderAuthClient(
      MockClient((_) async {
        expect(
          alarm.storedCount,
          isNull,
          reason: 'Clear proof before sending.',
        );
        return responds
            ? http.Response(jsonEncode(renewed.toJson()), 200)
            : http.Response('{}', 503);
      }),
      auth,
    );
    addTearDown(client.close);

    await auth.activateOwner(a);
    await reconcile();
    expect(
      alarm.fire(approved: await verifyColdAlarm(), cold: true),
      '12 cards due',
    );
    expect((await _refresh(client, original)).statusCode, 503);
    await reconcile();
    await reminder.setTime(hour: 7, minute: 15);
    expect(reminder.value.formattedTime, '07:15');
    expect(alarm.storedCount, isNull);
    alarm.restart();
    expect(
      alarm.fire(approved: await verifyColdAlarm(), cold: true),
      'generic',
    );

    responds = true;
    await _refresh(client, original);
    current = renewed;
    await auth.activateOwner(a);
    await reconcile();
    expect(reminder.value.formattedTime, '07:15');
    expect(
      alarm.fire(approved: await verifyColdAlarm(), cold: true),
      '12 cards due',
    );
  });

  test(
    'a GoTrue retry for the old account leaves the new owner active',
    () async {
      final accountA = _session(a);
      final accountB = _session(b);
      final alarm = _Alarm();
      final reminder = StudyReminderController(
        platform: alarm,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      late final SupabaseClient client;
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => client.auth.currentSession,
      );
      final firstAttempt = Completer<void>();
      final refreshTokensSent = <Object?>[];
      client = SupabaseClient(
        'https://fixture.invalid',
        'fixture',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: RecallReminderAuthClient(
          MockClient((request) async {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            if (request.url.queryParameters['grant_type'] == 'refresh_token') {
              refreshTokensSent.add(body['refresh_token']);
              if (refreshTokensSent.length == 1) {
                firstAttempt.complete();
                return http.Response('{}', 503);
              }
              return http.Response(jsonEncode(accountA.toJson()), 200);
            }
            final session = body['email'] == 'a@example.invalid'
                ? accountA
                : accountB;
            return http.Response(jsonEncode(session.toJson()), 200);
          }),
          auth,
        ),
      );
      addTearDown(client.dispose);
      await client.auth.signInWithPassword(
        email: 'a@example.invalid',
        password: 'fixture',
      );
      await auth.activateOwner(a);
      final refresh = client.auth.refreshSession();
      await firstAttempt.future;
      await auth.withAuthChange(() async {
        await client.auth.signInWithPassword(
          email: 'b@example.invalid',
          password: 'fixture',
        );
      });
      await auth.activateOwner(b);
      await reminder.setTime(hour: 9, minute: 0);
      await reminder.reconcile(
        ownerId: b,
        dueCount: 21,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );

      expect((await refresh).session?.user.id, a);
      expect(refreshTokensSent, [accountA.refreshToken, accountA.refreshToken]);
      expect(client.auth.currentUser?.id, b);
      expect(auth.verifyDelivery(alarm.candidate), isTrue);
      expect(reminder.value.enabled, isTrue);
      expect(reminder.value.formattedTime, '09:00');
      await reminder.setTime(hour: 9, minute: 15);
      expect(reminder.value.formattedTime, '09:15');
    },
  );

  test(
    'malformed success and offline retries keep reminder settings editable',
    () async {
      final current = _session(a);
      final alarm = _Alarm();
      final reminder = StudyReminderController(
        platform: alarm,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => current,
      );
      final malformedBodies = ['{', '[]', '{}', '{"access_token":"partial"}'];
      var attempt = 0;
      final client = RecallReminderAuthClient(
        MockClient((_) async {
          if (attempt == malformedBodies.length) {
            throw http.ClientException('synthetic offline');
          }
          return http.Response(malformedBodies[attempt++], 200);
        }),
        auth,
      );
      addTearDown(client.close);
      await auth.activateOwner(a);
      for (var i = 0; i <= malformedBodies.length; i++) {
        await expectLater(
          _refresh(client, current),
          throwsA(isA<http.ClientException>()),
        );
        expect(reminder.value.enabled, isTrue);
        expect(alarm.storedOwner, reminderSessionKey(current));
        expect(auth.canVerify(a), isFalse);
      }
      await reminder.setTime(hour: 7, minute: 15);
      expect(reminder.value.formattedTime, '07:15');
    },
  );

  test(
    'an expired restored owner can edit reminders through offline refresh',
    () async {
      Session session(String owner, DateTime expiry) {
        final payload = base64Url.encode(
          utf8.encode(
            jsonEncode({'exp': expiry.millisecondsSinceEpoch ~/ 1000}),
          ),
        );
        return Session(
          accessToken: 'fixture.$payload.synthetic',
          tokenType: 'bearer',
          refreshToken: 'fixture-refresh',
          user: _session(owner).user,
        );
      }

      SharedPreferences.setMockInitialValues({
        'recall_study_reminder_enabled:$a': true,
        'recall_study_reminder_hour:$a': 6,
        'recall_study_reminder_hour:$b': 9,
      });
      final alarm = _Alarm();
      final reminder = StudyReminderController(
        platform: alarm,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      final expired = session(a, DateTime.utc(2000));
      Session? current = expired;
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => current,
      );
      var offline = true;
      final client = RecallReminderAuthClient(
        MockClient((_) async {
          if (offline) throw http.ClientException('synthetic offline');
          return http.Response(jsonEncode(_session(a).toJson()), 200);
        }),
        auth,
      );
      addTearDown(client.close);
      await reminder.invalidateOwner();
      await expectLater(
        _refresh(client, current),
        throwsA(isA<http.ClientException>()),
      );
      await auth.activateOwner(b);
      expect(reminder.value.enabled, isFalse);
      await auth.activateOwner(a);
      expect(reminder.value.enabled, isTrue);
      expect(reminder.value.hour, 6);
      expect(await reminder.setEnabled(false), isTrue);
      expect(await reminder.setEnabled(true), isTrue);
      await reminder.setTime(hour: 7, minute: 15);

      await expectLater(
        _refresh(client, current),
        throwsA(isA<http.ClientException>()),
      );
      expect(reminder.value.formattedTime, '07:15');
      await reminder.reconcile(
        ownerId: a,
        dueCount: 12,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      expect(alarm.storedOwner, isNot(reminderSessionKey(expired)));
      expect(auth.canVerify(a), isFalse);
      expect(auth.verifyDelivery(alarm.candidate), isFalse);

      offline = false;
      await _refresh(client, current);
      await auth.activateOwner(a);
      expect(reminder.value.formattedTime, '19:00');
      final future = DateTime.now().add(const Duration(days: 1));
      final refreshed = session(a, future);
      current = refreshed;
      await auth.activateOwner(a);
      expect(reminder.value.formattedTime, '07:15');
      expect(alarm.storedOwner, reminderSessionKey(refreshed));
      expect(auth.canVerify(a), isTrue);

      await _refresh(client, current);
      current = session(b, future);
      await auth.activateOwner(a);
      expect(reminder.value.formattedTime, '19:00');
      await auth.activateOwner(b);
      expect(reminder.value.formattedTime, '09:00');
      expect(reminder.value.enabled, isFalse);

      await auth.withAuthChange(() async => current = null);
      await reminder.releaseOwner();
      await auth.activateOwner(a);
      expect(reminder.value.formattedTime, '19:00');
      expect(reminder.value.enabled, isFalse);
    },
  );

  test('a dropped refresh body preserves editable offline reminders', () async {
    SharedPreferences.setMockInitialValues({
      'recall_study_reminder_enabled:$a': true,
      'recall_study_reminder_hour:$a': 6,
      'recall_study_reminder_hour:$b': 9,
    });
    final reminder = StudyReminderController(
      platform: _Alarm(),
      clock: () => now,
    );
    addTearDown(reminder.dispose);
    final restored = _session(a)..expiresAt = 0;
    final auth = RecallReminderAuth(
      reminder: reminder,
      readSession: () => restored,
    );
    var attempts = 0;
    final client = RecallReminderAuthClient(
      MockClient.streaming((_, _) async {
        switch (attempts++) {
          case 0:
            Stream<List<int>> droppedBody() async* {
              yield utf8.encode('{');
              throw http.ClientException('synthetic interrupted body');
            }

            return http.StreamedResponse(droppedBody(), 200);
          case 1:
          case 2:
            throw http.ClientException('synthetic offline');
          default:
            return http.StreamedResponse(
              Stream.value(utf8.encode('{"error":"invalid_grant"}')),
              401,
            );
        }
      }),
      auth,
    );
    addTearDown(client.close);
    await auth.activateOwner(a);
    expect(reminder.value.formattedTime, '06:00');
    for (var attempt = 0; attempt < 3; attempt++) {
      await expectLater(
        _refresh(client, restored),
        throwsA(isA<http.ClientException>()),
      );
    }

    expect(reminder.value.enabled, isTrue);
    expect(reminder.value.formattedTime, '06:00');
    expect(await reminder.setEnabled(false), isTrue);
    await reminder.setTime(hour: 7, minute: 15);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('recall_study_reminder_enabled:$a'), isFalse);
    expect(prefs.getInt('recall_study_reminder_hour:$a'), 7);
    expect(prefs.getInt('recall_study_reminder_minute:$a'), 15);
    expect(prefs.getInt('recall_study_reminder_hour:$b'), 9);

    // GoTrue can revoke the session as soon as it receives this response.
    expect((await _refresh(client, restored)).statusCode, 401);
    expect(reminder.value.formattedTime, '19:00');
  });

  test('the saved alarm follows refreshes throughout account setup', () async {
    const config = RecallConfig(
      url: 'https://fixture.invalid',
      anonKey: 'fixture',
    );
    final payload = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'exp':
              DateTime.now()
                  .add(const Duration(days: 1))
                  .millisecondsSinceEpoch ~/
              1000,
        }),
      ),
    );
    Session session(String token) => Session(
      accessToken: 'fixture.$payload.$token',
      tokenType: 'bearer',
      refreshToken: 'fixture-refresh',
      user: _session(a).user,
    );

    final platform = _Alarm();
    final reminder = StudyReminderController(
      platform: platform,
      clock: () => now,
    );
    var current = session('original');
    final auth = RecallReminderAuth(
      reminder: reminder,
      readSession: () => current,
    );
    final client = RecallReminderAuthClient(
      MockClient((_) async => http.Response(jsonEncode(current.toJson()), 200)),
      auth,
    );
    final api = _RefreshApi([testCard(state: 2, due: now)])
      ..user = current.user
      ..deckCounts = {1: (due: 12, neu: 0)};
    final writer = LocalReviewStore();
    await writer.activateOwner(a);
    await writer.saveSnapshot(
      decks: api.decks,
      queue: api.queue,
      globalDueCount: 12,
      globalDueUpdatedAt: now,
    );
    final readingPrefs = Completer<void>();
    final releasePrefs = Completer<void>();
    final fetchingQueue = Completer<void>();
    final releaseQueue = Completer<void>();
    final prefs = RecallPrefsController(
      api: api,
      prefsLoader: () async {
        readingPrefs.complete();
        await releasePrefs.future;
        return SharedPreferences.getInstance();
      },
    );
    api.beforeQueue = () async {
      if (!fetchingQueue.isCompleted) fetchingQueue.complete();
      await releaseQueue.future;
    };

    void activateReminder(String ownerId) {
      if (prefs.isActiveOwner(ownerId)) auth.activateOwner(ownerId).ignore();
    }

    final store = LocalReviewStore();
    await store.releaseOwner();
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(clock: () => now),
      store: store,
      prefs: prefs,
      clock: () => now,
      withDueChange: reminder.withDueChange,
      beforeSessionLoad: () async {
        auth.recordOwner(a).ignore();
        await store.activateOwner(a);
        await prefs.activateOwner(a);
        activateReminder(a);
      },
      onTokenRefreshedDuringSetup: activateReminder,
    );
    addTearDown(() async {
      if (!releasePrefs.isCompleted) releasePrefs.complete();
      if (!releaseQueue.isCompleted) releaseQueue.complete();
      await Future<void>.delayed(Duration.zero);
      controller.dispose();
      prefs.dispose();
      reminder.dispose();
      client.close();
      await api.authChanges.close();
    });
    Future<void> latestReconciliation = Future<void>.value();
    controller.addListener(() {
      final state = controller.state;
      latestReconciliation = reminder.reconcile(
        ownerId: a,
        dueCount: state.globalDueCount,
        dueCountUpdatedAt: state.globalDueUpdatedAt,
        lastReviewedAt: state.lastReviewedAt,
        reviewActivityKnown: state.reviewActivityKnown,
      )..ignore();
    });

    Future<void> refresh(String token) async {
      await _refresh(client, current);
      current = session(token);
      api.authChanges.add(AuthState(AuthChangeEvent.tokenRefreshed, current));
    }

    Future<void> confirmSavedAlarm() async {
      await latestReconciliation;
      final approved = await verifyAndroidReminderInBackground(
        config: config,
        candidate: platform.candidate,
        readSession: (_) async => jsonEncode(current.toJson()),
        clock: () => now.add(const Duration(hours: 1)),
      );
      // Simulate a cold alarm with only the persisted candidate and the real
      // saved-session verifier's response.
      expect(platform.fire(approved: approved, cold: true), '12 cards due');
      expect(platform.candidate?['ownerKey'], reminderSessionKey(current));
    }

    api.authChanges.add(AuthState(AuthChangeEvent.signedIn, current));
    final setup = controller.load();
    await readingPrefs.future;
    await refresh('during-preferences');
    expect(platform.armed, isFalse);
    releasePrefs.complete();
    await fetchingQueue.future;
    await latestReconciliation;
    expect(
      platform.storedOwner,
      reminderSessionKey(current),
      reason: 'Account setup must bind the token refreshed during preferences.',
    );

    await refresh('during-queue-load');
    await latestReconciliation;
    expect(
      platform.storedOwner,
      reminderSessionKey(current),
      reason: 'A refresh cannot wait for the first network queue load.',
    );
    expect(releaseQueue.isCompleted, isFalse);
    releaseQueue.complete();
    await setup;
    await confirmSavedAlarm();
  });

  for (final operation in ['sign-in', 'switch', 'sign-out', 'sync', 'rating']) {
    test(
      '$operation remains safe at every alarm and restart boundary',
      () async {
        final random = Random(414);
        for (var restart = -1; restart < 5; restart++) {
          final platform = _Alarm()..armed = true;
          final reminder = StudyReminderController(
            platform: platform,
            clock: () => now,
          );
          try {
            final changesOwner =
                operation.startsWith('sign') || operation == 'switch';
            final oldOwner = operation == 'sign-in' ? null : a;
            final newOwner = operation == 'sign-out'
                ? null
                : (changesOwner ? b : a);
            final oldCount = operation == 'sync' ? 0 : random.nextInt(20) + 1;
            final newCount = operation == 'rating'
                ? 0
                : random.nextInt(20) + 21;
            Session? current = oldOwner == null ? null : _session(oldOwner);
            int? snapshot = oldOwner == null ? null : oldCount;
            final auth = RecallReminderAuth(
              reminder: reminder,
              readSession: () => current,
            );

            Future<void> reconcile() => reminder.reconcile(
              ownerId: current!.user.id,
              dueCount: snapshot,
              dueCountUpdatedAt: now,
              lastReviewedAt: null,
              reviewActivityKnown: true,
            );

            if (oldOwner != null) {
              await reminder.activateOwner(oldOwner);
              await reconcile();
            }

            var step = 0;
            var expectedProof = oldOwner != null;
            void fire({required bool countReady}) {
              if (step == restart) {
                platform.restart();
                expectedProof = false;
              }
              final expected = expectedProof && countReady ? snapshot : null;
              expect(
                platform.armed,
                isTrue,
                reason: 'step $step, restart $restart',
              );
              final approved = auth.verifyDelivery(platform.candidate);
              final delivered = approved ? platform.count : null;
              expect(
                delivered,
                expected,
                reason: 'step $step, restart $restart',
              );
              expect(platform.fire(approved: approved), switch (expected) {
                null => 'generic',
                0 => null,
                _ => '$expected cards due',
              });
              step++;
            }

            fire(countReady: true);
            if (changesOwner) {
              await auth.withAuthChange(() async {
                expect(auth.canVerify(current?.user.id ?? a), isFalse);
                expectedProof = false;
                fire(countReady: false);
                current = newOwner == null ? null : _session(newOwner);
                snapshot = newOwner == null ? null : newCount;
                fire(countReady: false);
              });
              if (newOwner != null) {
                expect(auth.canVerify(newOwner), isTrue);
                await reminder.activateOwner(newOwner);
                expectedProof = true;
              }
              fire(countReady: false);
              if (newOwner != null) await reconcile();
              fire(countReady: true);
            } else {
              final oldCandidate = platform.candidate;
              await reminder.withDueChange(() async {
                expect(auth.verifyDelivery(oldCandidate), isFalse);
                fire(countReady: false);
                snapshot = newCount;
                expect(auth.verifyDelivery(oldCandidate), isFalse);
                fire(countReady: false);
                await reconcile();
                fire(countReady: false);
              });
              await reconcile();
              fire(countReady: true);
            }
            expect(step, 5);
          } finally {
            reminder.dispose();
          }
        }
      },
    );
  }

  test(
    'a sync without state notifications restores the current due count',
    () async {
      final platform = _Alarm();
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      addTearDown(reminder.dispose);
      await reminder.activateOwner(a);
      await reminder.reconcile(
        ownerId: a,
        dueCount: 12,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      final candidate = platform.candidate;
      await reminder.withDueChange(
        () async {},
        readCurrentCount: (ownerId) {
          expect(ownerId, a);
          return (count: 12, updatedAt: now);
        },
      );
      // The next queued operation waits for the sync's reminder work.
      await reminder.setTime(hour: 19, minute: 0);
      expect(platform.count, 12);
      expect(reminder.canDeliverCount(a, candidate), isTrue);
    },
  );

  test(
    'overlapping changes deny old delivery proof while a native write hangs',
    () async {
      final platform = _Alarm();
      final reminder = StudyReminderController(
        platform: platform,
        clock: () => now,
      );
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => _session(a),
      );
      addTearDown(reminder.dispose);
      await reminder.activateOwner(a);

      Future<void> reconcile(int count) => reminder.reconcile(
        ownerId: a,
        dueCount: count,
        dueCountUpdatedAt: now,
        lastReviewedAt: null,
        reviewActivityKnown: true,
      );
      await reconcile(0);
      final oldCandidate = platform.candidate;
      expect(auth.verifyDelivery(oldCandidate), isTrue);

      final releaseWrite = Completer<void>();
      final endSync = Completer<void>();
      platform.beforeCountWrite = () => releaseWrite.future;
      final syncing = reminder.withDueChange(() => endSync.future);
      await reminder.withDueChange(() async {});
      expect(platform.count, 0);
      expect(auth.verifyDelivery(oldCandidate), isFalse);

      releaseWrite.complete();
      endSync.complete();
      await syncing;
      await reconcile(11);
      expect(platform.count, 11);
      expect(auth.verifyDelivery(oldCandidate), isFalse);
      expect(auth.verifyDelivery(platform.candidate), isTrue);
    },
  );

  test(
    'the real review load, sync, and rating survive failed or hung reminder I/O',
    () async {
      for (final hangs in [false, true]) {
        final platform = _Alarm();
        final dependencies = await createSanitizedAcceptanceDependencies(
          scenario: AcceptanceScenario.rich,
          now: now,
          reminderPlatform: platform,
        );
        try {
          final reminder = dependencies.studyReminder;
          final controller = dependencies.reviewController;
          await reminder.setEnabled(true);
          Future<void> captureReviewState() => reminder.reconcile(
            ownerId: controller.currentUser!.id,
            dueCount: controller.state.globalDueCount,
            dueCountUpdatedAt: controller.state.globalDueUpdatedAt,
            lastReviewedAt: null,
            reviewActivityKnown: false,
          );
          controller.addListener(() => captureReviewState().ignore());
          await captureReviewState();
          expect(platform.count, isPositive);

          final writeEntered = Completer<void>();
          final releaseWrite = Completer<void>();
          platform.beforeCountWrite = () async {
            if (!writeEntered.isCompleted) writeEntered.complete();
            if (hangs) {
              await releaseWrite.future;
            } else {
              throw StateError('synthetic reminder failure');
            }
          };
          try {
            final loading = controller.load();
            await writeEntered.future;
            await loading;
            await controller.syncPending();
            controller.flip();
            final reviewsBefore = controller.state.reviewedThisSession;
            await controller.rate(Rating.good);
            expect(controller.state.reviewedThisSession, reviewsBefore + 1);
            expect(releaseWrite.isCompleted, isFalse);
          } finally {
            releaseWrite.complete();
          }
          await captureReviewState();
          expect(platform.count, controller.state.globalDueCount);
          expect(platform.armed, isTrue);
        } finally {
          dependencies.dispose();
        }
      }
    },
  );

  test('an in-flight startup read cannot restore an earlier account', () async {
    final platform = _Alarm();
    final reminder = StudyReminderController(
      platform: platform,
      clock: () => now,
    );
    addTearDown(reminder.dispose);
    final old = _session(a);
    Session? current = old;
    final auth = RecallReminderAuth(
      reminder: reminder,
      readSession: () => current,
    );
    final slowRead = Completer<String?>();
    final restoring = auth.readRestorableSession(() => slowRead.future);

    await reminder.activateOwner(a);
    await auth.withAuthChange(() async {
      current = _session(b);
    });
    slowRead.complete(jsonEncode(old.toJson()));

    expect(await restoring, isNull);
    expect(auth.canVerify(b), isTrue);
    expect(auth.canVerify(a), isFalse);
    expect(platform.count, isNull);
  });
}
