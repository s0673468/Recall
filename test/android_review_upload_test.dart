import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:health_anki_flutter/core/background/android_review_upload.dart';
import 'package:health_anki_flutter/core/config/recall_config.dart';
import 'package:health_anki_flutter/features/auth/data/secure_session_storage.dart';
import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthState, SupabaseClient, User;

import 'support/recall_test_harness.dart';

const _config = RecallConfig(
  url: 'https://example.invalid',
  anonKey: 'fixture',
);
const _owner = User(
  id: 'fixture-owner',
  appMetadata: {},
  userMetadata: null,
  aud: 'authenticated',
  createdAt: '',
);

String _session({bool expired = false}) {
  final date = DateTime.now().add(Duration(hours: expired ? -1 : 1));
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'exp': date.millisecondsSinceEpoch ~/ 1000})),
  );
  return jsonEncode({
    'access_token': 'fixture.$payload.fixture',
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'user': _owner.toJson(),
  });
}

Map<String, dynamic> _entry(int id, DateTime at) => {
  'client_id': 'event-$id',
  'card_id': id,
  'guid': 'g$id',
  'rating': 3,
  'last_review': at.toIso8601String(),
  'due': at.add(const Duration(days: 2)).toIso8601String(),
  'stability': 2.0,
  'difficulty': 5.0,
  'state': 2,
  'device': 'android',
};

http.Response _error(int status, String code) => http.Response(
  jsonEncode({'code': code, 'message': 'fixture failure'}),
  status,
  headers: {'content-type': 'application/json'},
);

/// An in-memory model of the existing RPC's idempotency boundary.
class _Rpc {
  final attempts = <String>[];
  final receipts = <String, int>{};
  final reps = <int, int>{};
  Future<void> Function()? beforeApply;
  String? loseReplyFor;
  Map<String, http.Response> failures = {};

  Future<http.Response> send(http.Request request) async {
    expect(request.method, 'POST');
    expect(request.url.path, '/rest/v1/rpc/apply_review');
    expect(request.headers['authorization'], startsWith('Bearer fixture.'));
    final params = jsonDecode(request.body) as Map<String, dynamic>;
    final id = params['p_client_event_id'] as String;
    attempts.add(id);
    await beforeApply?.call();
    final failure = failures[id];
    if (failure != null) return failure;
    final receipt = receipts.putIfAbsent(id, () {
      reps.update(
        params['p_card_id'] as int,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      return receipts.length + 1;
    });
    if (id == loseReplyFor) {
      throw http.ClientException('fixture connection lost');
    }
    return http.Response(
      '$receipt',
      200,
      request: request,
      headers: {'content-type': 'application/json'},
    );
  }
}

class _ForegroundApi extends RecallApi {
  const _ForegroundApi(super.client);

  @override
  User get currentUser => _owner;

  @override
  Stream<AuthState> get onAuthStateChange => const Stream.empty();
}

class _LocalHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalReviewStore store;
  late String? saved;
  late DateTime now;
  late _Rpc rpc;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = LocalReviewStore();
    await store.activateOwner(_owner.id);
    saved = _session();
    now = DateTime.now().toUtc();
    rpc = _Rpc();
  });

  Future<void> queue(int id) async {
    await store.enqueueReview(
      _entry(id, now.subtract(const Duration(minutes: 2))),
    );
  }

  Future<ReviewUploadResult> upload({
    LocalReviewStore? from,
    Future<String?> Function(String)? readSession,
  }) => runAndroidReviewUpload(
    config: _config,
    mayReplay: () async => true,
    readSession: readSession ?? (_) async => saved,
    store: from ?? store,
    transport: MockClient(rpc.send),
    clock: () => now,
  );

  test('drains only the stored owner and preserves daily receipts', () async {
    await queue(1);
    const otherOwner = 'fixture-other-owner';
    final otherScope = LocalReviewStore.reviewScopeForOwner(otherOwner);
    await store.enqueueReview(_entry(2, now), ownerScope: otherScope);

    final run = await upload();
    expect(run, (outcome: ReviewUploadOutcome.drained, count: 1, retry: false));
    expect(rpc.attempts, ['event-1']);
    expect(rpc.reps, {1: 1});
    expect(await store.outbox(), isEmpty);
    expect(await store.outbox(ownerScope: otherScope), hasLength(1));
    expect(
      await store.dailyReviewEvents(now: now, includePending: false),
      hasLength(1),
    );
  });

  test(
    'partial send keeps failed and following entries durably queued',
    () async {
      await queue(1);
      await queue(2);
      await queue(3);
      rpc.failures['event-2'] = _error(503, '503');

      final run = await upload();
      expect(run, (
        outcome: ReviewUploadOutcome.partial,
        count: 1,
        retry: true,
      ));
      expect(rpc.attempts, ['event-1', 'event-2']);
      expect(rpc.reps, {1: 1});
      expect((await store.outbox()).map((row) => row['client_id']), [
        'event-2',
        'event-3',
      ]);
      expect((await store.outbox()).last['delivery_attempted'], false);
    },
  );

  test('401 leaves all entries and only reads the secure session', () async {
    await queue(1);
    await queue(2);
    rpc.failures['event-1'] = _error(401, 'PGRST301');
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return saved;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final before = saved;
    final run = await upload(readSession: readRecallBackgroundSession);
    expect(run, (outcome: ReviewUploadOutcome.failed, count: 0, retry: true));
    expect(rpc.attempts, ['event-1']);
    expect(await store.outbox(), hasLength(2));
    expect(calls.map((call) => call.method), ['read', 'read']);
    for (final call in calls) {
      expect(
        call.arguments['key'],
        recallSessionKeysForUrl(_config.url).secureKey,
      );
      expect(
        call.arguments['options']['storageNamespace'],
        'recall_auth_session',
      );
      expect(call.arguments['options']['resetOnError'], 'false');
      expect(call.arguments['options']['migrateOnAlgorithmChange'], 'false');
    }
    expect(saved, before);
  });

  test('expired or replaced sessions never send queued ratings', () async {
    await queue(1);
    saved = _session(expired: true);
    expect((await upload()).retry, true);
    expect((await store.outbox()).single['delivery_attempted'], false);

    saved = _session();
    var reads = 0;
    final run = await upload(
      readSession: (_) async => reads++ == 0 ? saved : null,
    );
    expect(run.retry, true);
    expect(rpc.attempts, isEmpty);
    expect(await store.outbox(), hasLength(1));
  });

  test('keeps an entry when apply_review is unavailable', () async {
    await queue(1);
    rpc.failures['event-1'] = _error(404, 'PGRST202');
    expect((await upload()).retry, true);
    expect(rpc.attempts, ['event-1']);
    expect(await store.outbox(), hasLength(1));
  });

  test(
    'replays a commit whose acknowledgement was lost exactly once',
    () async {
      await queue(1);
      rpc.loseReplyFor = 'event-1';
      expect((await upload()).retry, true);
      expect((await store.outbox()).single['client_id'], 'event-1');

      SharedPreferences.resetStatic();
      rpc.loseReplyFor = null;
      expect((await upload(from: LocalReviewStore())).count, 1);
      expect(rpc.attempts, ['event-1', 'event-1']);
      expect(rpc.reps, {1: 1});
      expect(rpc.receipts, hasLength(1));
      expect(await store.outbox(), isEmpty);
    },
  );

  test(
    'deadline aborts a silent socket and the next drain replays its ID',
    () async {
      await queue(1);
      const channel = MethodChannel('com.german.ankiReview/reviewLocks');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final closeSeen = Completer<void>();
      int? holder;
      var nextToken = 0;
      var releases = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'acquireDrain':
            if (holder != null) return null;
            return holder = ++nextToken;
          case 'renewDrain':
            return holder == call.arguments;
          case 'releaseDrain':
            expect(call.arguments, holder);
            holder = null;
            releases++;
          case 'acquireOutbox':
          case 'releaseOutbox':
            break;
          default:
            fail('Unexpected lock message: ${call.method}');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      Socket? stalledSocket;
      addTearDown(() => stalledSocket?.destroy());
      final attempts = <String>[];
      final accepted = <String, int>{};
      server.listen((request) async {
        expect(request.uri.path, '/rest/v1/rpc/apply_review');
        final params =
            jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final eventId = params['p_client_event_id'] as String;
        attempts.add(eventId);
        final logId = accepted.putIfAbsent(
          eventId,
          () => accepted.length + 101,
        );
        if (attempts.length == 1) {
          // Model a server that commits and never returns response headers.
          stalledSocket = await request.response.detachSocket(
            writeHeaders: false,
          );
          stalledSocket!.listen((_) {}, onDone: closeSeen.complete);
          return;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(logId);
        await request.response.close();
      });

      final transport = HttpOverrides.runWithHttpOverrides(
        http.Client.new,
        _LocalHttpOverrides(),
      );
      addTearDown(transport.close);
      final client = SupabaseClient(
        'http://127.0.0.1:${server.port}',
        'fixture',
        httpClient: transport,
        accessToken: () async => 'fixture-access-token',
      );
      addTearDown(client.dispose);
      final nativeStore = LocalReviewStore(androidLocks: true);
      await nativeStore.activateOwner(_owner.id);
      final controller = ReviewController(
        api: _ForegroundApi(client),
        engine: FsrsEngine(),
        store: nativeStore,
        reviewSendTimeout: const Duration(seconds: 1),
      );
      addTearDown(controller.dispose);

      await controller.syncPending().timeout(const Duration(seconds: 5));
      await closeSeen.future.timeout(const Duration(seconds: 5));
      expect(releases, 1);
      expect(holder, isNull);
      expect((await nativeStore.outbox()).single['client_id'], 'event-1');

      await controller.syncPending().timeout(const Duration(seconds: 5));
      expect(releases, 2);
      expect(attempts, ['event-1', 'event-1']);
      expect(accepted, {'event-1': 101});
      expect(await nativeStore.outbox(), isEmpty);
    },
  );

  test(
    'foreground and background contenders share one Android drain',
    () async {
      await queue(1);
      await queue(2);
      // Old installations may carry identical copies that predate the
      // producer's current de-duplication checks.
      final rows = await store.outbox();
      final prefs = await SharedPreferences.getInstance();
      final scope = LocalReviewStore.reviewScopeForOwner(_owner.id);
      await prefs.setString(
        'recall_outbox_v1:owner:$scope',
        jsonEncode([rows.first, ...rows]),
      );
      const channel = MethodChannel('com.german.ankiReview/reviewLocks');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final foregroundWaiting = Completer<void>();
      Completer<void>? drainRelease;
      Completer<void>? outboxRelease;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'acquireDrain':
            if (drainRelease != null) {
              foregroundWaiting.complete();
              await drainRelease!.future;
            }
            drainRelease = Completer<void>();
            return 1;
          case 'renewDrain':
            return drainRelease != null;
          case 'releaseDrain':
            drainRelease!.complete();
            drainRelease = null;
          case 'acquireOutbox':
            while (outboxRelease != null) {
              await outboxRelease!.future;
            }
            outboxRelease = Completer<void>();
          case 'releaseOutbox':
            outboxRelease!.complete();
            outboxRelease = null;
          default:
            fail('Unexpected review lock method: ${call.method}');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final foregroundStore = LocalReviewStore(androidLocks: true);
      await foregroundStore.activateOwner(_owner.id);
      // A different SharedPreferences cache models the second Flutter engine.
      SharedPreferences.resetStatic();
      final backgroundStore = LocalReviewStore(androidLocks: true);
      final sending = Completer<void>();
      final release = Completer<void>();
      rpc.beforeApply = () async {
        if (!sending.isCompleted) sending.complete();
        await release.future;
      };
      final foregroundApi = FakeRecallApi([
        testCard(),
        testCard(id: 2),
        testCard(id: 3),
      ])..user = _owner;
      final foreground = ReviewController(
        api: foregroundApi,
        engine: FsrsEngine(),
        store: foregroundStore,
      );
      addTearDown(foreground.dispose);

      final running = upload(from: backgroundStore);
      await sending.future.timeout(const Duration(seconds: 5));
      final foregroundSync = foreground.syncPending();
      await foregroundWaiting.future.timeout(const Duration(seconds: 5));
      expect(foregroundApi.applied, isEmpty);
      release.complete();
      expect((await running).count, 2);
      await foregroundSync.timeout(const Duration(seconds: 5));

      expect(rpc.attempts, ['event-1', 'event-2']);
      expect(rpc.reps, {1: 1, 2: 1});
      expect(foregroundApi.applied, isEmpty);
      expect(await foregroundStore.outbox(), isEmpty);

      // The foreground cache still predates the background engine's ACKs.
      // ACKing a later entry must not resurrect those two records.
      await backgroundStore.enqueueReview(_entry(3, now), ownerScope: scope);
      await foreground.syncPending();
      expect(foregroundApi.applied.map((entry) => entry['client_id']), [
        'event-3',
      ]);
      expect(foregroundApi.server.cards[3]!.reps, 1);
      expect(await foregroundStore.outbox(), isEmpty);
    },
  );

  test(
    'Undo works in its window and refuses a rating uploaded in background',
    () async {
      final controller = ReviewController(
        api: FakeRecallApi([testCard()])..user = _owner,
        engine: FsrsEngine(),
        store: store,
        clock: () => now,
        reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
        reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
      );
      addTearDown(controller.dispose);
      await controller.load();
      controller.flip();
      await controller.rate(Rating.good);
      expect(controller.canUndo, true);
      expect((await upload()).outcome, ReviewUploadOutcome.started);
      await controller.undo();
      expect(await store.outbox(), isEmpty);
      expect(rpc.attempts, isEmpty);

      controller.flip();
      await controller.rate(Rating.good);
      await controller.syncPending(preserveUndo: true);
      expect(await store.outbox(), hasLength(1));
      now = now.add(const Duration(minutes: 2));
      expect((await upload()).count, 1);
      await controller.undo();

      expect(controller.state.reviewedThisSession, 1);
      expect(controller.canUndo, false);
      expect(
        controller.flagNotice,
        'That rating is already sent, so it can’t be undone.',
      );
      expect(rpc.reps, {1: 1});
      expect(await store.outbox(), isEmpty);
    },
  );
}
