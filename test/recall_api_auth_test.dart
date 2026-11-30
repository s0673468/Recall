import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/reminders/application/recall_reminder_auth.dart';
import 'package:health_anki_flutter/features/reminders/application/study_reminder_controller.dart';
import 'package:health_anki_flutter/features/review/data/recall_api.dart';

class _BlockingSessionCallbacks {
  final persistEntered = Completer<void>();
  final persistRelease = Completer<void>();
  final removeEntered = Completer<void>();
  final removeRelease = Completer<void>();
  String? value;

  Future<void> persistSession(String persistSessionString) async {
    value = persistSessionString;
    if (!persistEntered.isCompleted) persistEntered.complete();
    await persistRelease.future;
  }

  Future<void> removePersistedSession() async {
    value = null;
    if (!removeEntered.isCompleted) removeEntered.complete();
    await removeRelease.future;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.german.ankiReview/studyReminder');

  for (final hangs in [false, true]) {
    test('sign-in and SDK refresh keep the session when reminder clear '
        '${hangs ? 'hangs' : 'throws'}', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final release = Completer<void>();
      addTearDown(release.complete);
      final clears = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setOwner' && call.arguments == null) {
          clears.add(call.method);
          if (hangs) await release.future;
          throw PlatformException(code: 'synthetic_reminder_failure');
        }
        return null;
      });
      final reminder = StudyReminderController(
        nativeTimeout: const Duration(seconds: 10),
      );
      addTearDown(reminder.dispose);
      late final SupabaseClient client;
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => client.auth.currentSession,
      );
      final sent = <String?>[];
      client = _authClient(
        wrap: (transport) => RecallReminderAuthClient(transport, auth),
        onToken: sent.add,
      );
      addTearDown(client.dispose);
      String? saved;
      final api = RecallApi(
        client,
        withAuthChange: auth.withAuthChange,
        persistSession: (session) async => saved = session,
      );
      final events = StreamIterator(client.auth.onAuthStateChange);
      addTearDown(events.cancel);

      await api
          .signIn(email: 'person@example.invalid', password: 'sample')
          .timeout(const Duration(seconds: 2));
      final person = api.currentUser?.id;
      expect(person, isNotNull);
      expect(auth.canVerify(person!), isTrue);
      expect(jsonDecode(saved!), containsPair('refresh_token', 'refresh'));
      expect(await events.moveNext(), isTrue);
      expect(events.current.event, AuthChangeEvent.signedIn);
      expect(clears, ['setOwner']);

      // A new owner proof puts refresh on its own clear call.
      await reminder.recordOwner(person);
      final refresh = await client.auth.refreshSession().timeout(
        const Duration(seconds: 2),
      );
      expect(refresh.session?.refreshToken, 'refreshed');
      expect(api.currentUser?.id, person);
      expect(auth.canVerify(person), isTrue);
      expect(await events.moveNext(), isTrue);
      expect(events.current.event, AuthChangeEvent.tokenRefreshed);
      expect(sent, ['password', 'refresh_token']);
      expect(clears, ['setOwner', 'setOwner']);
      expect(release.isCompleted, isFalse);
    });
  }

  for (final revokes in [false, true]) {
    final outcome = revokes ? 'revocation' : 'account replacement';
    test('refresh $outcome clears the previous reminder owner', () async {
      const a = '00000000-0000-0000-0000-000000000001';
      const b = '00000000-0000-0000-0000-000000000002';
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      late final SupabaseClient client;
      final ownersAtClear = <String?>[];
      final messenger = binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setOwner' && call.arguments == null) {
          ownersAtClear.add(client.auth.currentUser?.id);
        }
        return null;
      });
      SharedPreferences.setMockInitialValues({
        'recall_study_reminder_enabled:$a': true,
        'recall_study_reminder_hour:$a': 6,
        'recall_study_reminder_hour:$b': 9,
      });
      final reminder = StudyReminderController();
      addTearDown(reminder.dispose);
      final auth = RecallReminderAuth(
        reminder: reminder,
        readSession: () => client.auth.currentSession,
      );
      client = _authClient(
        wrap: (transport) => RecallReminderAuthClient(transport, auth),
        refreshOwner: b,
        revokeRefresh: revokes,
      );
      addTearDown(client.dispose);
      await client.auth.signInWithPassword(
        email: 'person@example.invalid',
        password: 'sample',
      );
      await auth.activateOwner(a);
      expect(reminder.value.enabled, isTrue);
      expect(reminder.value.formattedTime, '06:00');

      final refresh = client.auth.refreshSession();
      if (revokes) {
        await expectLater(refresh, throwsA(isA<AuthException>()));
      } else {
        await refresh;
      }
      expect(ownersAtClear, [a]);
      expect(client.auth.currentUser?.id, revokes ? null : b);
      expect(reminder.value.enabled, isFalse);
      expect(reminder.value.formattedTime, '19:00');
      await auth.activateOwner(a);
      await expectLater(reminder.setEnabled(true), throwsStateError);
      await expectLater(reminder.setTime(hour: 8, minute: 0), throwsStateError);
      if (!revokes) {
        await auth.activateOwner(b);
        expect(reminder.value.enabled, isFalse);
        expect(reminder.value.formattedTime, '09:00');
      }
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('recall_study_reminder_enabled:$a'), isTrue);
      expect(prefs.getInt('recall_study_reminder_hour:$a'), 6);
    });
  }

  test('native sign-in awaits explicit secure session persistence', () async {
    final storage = _BlockingSessionCallbacks();
    final client = _authClient();
    addTearDown(client.dispose);
    final api = RecallApi(
      client,
      persistSession: storage.persistSession,
      removePersistedSession: storage.removePersistedSession,
    );
    var completed = false;

    final signIn = api
        .signIn(email: 'person@example.com', password: 'secret')
        .then((_) => completed = true);
    await storage.persistEntered.future;

    expect(completed, isFalse);
    expect(
      jsonDecode(storage.value!),
      containsPair('refresh_token', 'refresh'),
    );

    storage.persistRelease.complete();
    await signIn;
    expect(completed, isTrue);
  });

  test('native sign-out awaits secure deletion', () async {
    final storage = _BlockingSessionCallbacks()..persistRelease.complete();
    final client = _authClient();
    addTearDown(client.dispose);
    final api = RecallApi(
      client,
      persistSession: storage.persistSession,
      removePersistedSession: storage.removePersistedSession,
    );
    await api.signIn(email: 'person@example.com', password: 'secret');
    var completed = false;

    final signOut = api.signOut().then((_) => completed = true);
    await storage.removeEntered.future;

    expect(completed, isFalse);

    storage.removeRelease.complete();
    await signOut;
    expect(completed, isTrue);
  });

  test('remote failure completes after Supabase clears local auth', () async {
    final client = _authClient(failLogout: true);
    addTearDown(client.dispose);
    var deletionAttempted = false;
    final api = RecallApi(
      client,
      persistSession: (_) async {},
      removePersistedSession: () async {
        deletionAttempted = true;
      },
    );
    await api.signIn(email: 'person@example.com', password: 'secret');

    await expectLater(api.signOut(), completes);

    expect(deletionAttempted, isTrue);
    expect(client.auth.currentSession, isNull);
  });

  test('native sign-in fails closed when secure persistence fails', () async {
    final client = _authClient();
    addTearDown(client.dispose);
    var deletionAttempted = false;
    final api = RecallApi(
      client,
      persistSession: (_) async => throw StateError('Keychain unavailable'),
      removePersistedSession: () async {
        deletionAttempted = true;
      },
    );

    await expectLater(
      api.signIn(email: 'person@example.com', password: 'secret'),
      throwsStateError,
    );

    expect(client.auth.currentSession, isNull);
    expect(deletionAttempted, isTrue);
  });
}

SupabaseClient _authClient({
  bool failLogout = false,
  String? refreshOwner,
  bool revokeRefresh = false,
  http.Client Function(http.Client)? wrap,
  void Function(String?)? onToken,
}) {
  final transport = MockClient((request) async {
    if (request.url.path.endsWith('/token')) {
      final grant = request.url.queryParameters['grant_type'];
      onToken?.call(grant);
      final refresh = grant == 'refresh_token';
      if (refresh && revokeRefresh) {
        return http.Response(
          '{"code":"refresh_token_not_found","message":"synthetic revocation"}',
          401,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        jsonEncode({
          'access_token': 'access',
          'token_type': 'bearer',
          'expires_in': 3600,
          'refresh_token': refresh ? 'refreshed' : 'refresh',
          'user': {
            'id':
                (refresh ? refreshOwner : null) ??
                '00000000-0000-0000-0000-000000000001',
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': 'person@example.com',
            'app_metadata': <String, dynamic>{},
            'user_metadata': <String, dynamic>{},
            'created_at': '2026-07-14T10:00:00.000Z',
            'updated_at': '2026-07-14T10:00:00.000Z',
          },
        }),
        200,
        request: request,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.url.path.endsWith('/logout')) {
      return http.Response(
        failLogout ? 'offline' : '',
        failLogout ? 503 : 204,
        request: request,
      );
    }
    return http.Response('not found', 404, request: request);
  });
  return SupabaseClient(
    'https://example.supabase.co',
    'anon-key',
    httpClient: wrap?.call(transport) ?? transport,
    authOptions: const AuthClientOptions(autoRefreshToken: false),
  );
}
