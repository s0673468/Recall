import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'study_reminder_controller.dart';

// A per-token marker that can be reproduced from secure storage after the
// activity closes. The alarm never receives an account ID or a bearer token.
String reminderSessionKey(Session session) => sha256
    .convert(
      utf8.encode(
        'recall.reminder.session/v1:${session.user.id}:${session.accessToken}',
      ),
    )
    .toString()
    .substring(0, 32);

/// A native reminder must forget its owner before GoTrue can change its
/// session. The auth stream alone arrives after that change.
class RecallReminderAuth {
  final StudyReminderController reminder;
  final Session? Function() readSession;

  int _interactiveChanges = 0;
  Completer<void>? _interactiveSettled;
  Session? _unverifiedSession;
  bool _localSettingsAllowed = false;
  bool _authMutationStarted = false;

  RecallReminderAuth({required this.reminder, required this.readSession});

  bool canVerify(String ownerId) {
    final session = readSession();
    return _interactiveChanges == 0 &&
        session != null &&
        !session.isExpired &&
        !identical(session, _unverifiedSession) &&
        session.user.id == ownerId;
  }

  bool verifyDelivery(Object? candidate) {
    final ownerId = readSession()?.user.id;
    return ownerId != null &&
        canVerify(ownerId) &&
        reminder.canDeliverCount(ownerId, candidate);
  }

  Future<void> recordOwner(String ownerId) async {
    final session = readSession();
    if (session == null || !canVerify(ownerId)) return;
    await reminder.recordOwner(ownerId, ownerKey: reminderSessionKey(session));
  }

  Future<void> activateOwner(String ownerId) {
    final session = readSession();
    if (_interactiveChanges != 0 ||
        session == null ||
        session.user.id != ownerId) {
      return Future<void>.value();
    }
    if (canVerify(ownerId)) {
      // Preferences may have loaded across a refresh. Bind the current token
      // before initialize can select an owner with a random marker.
      recordOwner(ownerId).ignore();
    } else if (identical(session, _unverifiedSession)) {
      if (!_localSettingsAllowed) return Future<void>.value();
    } else {
      // An expired session restored offline can load its local settings with
      // a marker that cannot match the saved session's delivery proof.
      reminder.invalidateOwner().ignore();
      _unverifiedSession = session;
      _localSettingsAllowed = true;
    }
    return reminder.activateOwner(ownerId);
  }

  Future<void> waitForInteractiveAuth() async {
    var settled = _interactiveSettled;
    while (settled != null) {
      await settled.future;
      settled = _interactiveSettled;
    }
  }

  Future<void> withAuthChange(Future<void> Function() change) async {
    _interactiveChanges++;
    _interactiveSettled ??= Completer<void>();
    try {
      _invalidate();
      // Delivery stays unverified through the network response and any strict
      // persistence or rollback performed by RecallApi.
      await change();
    } finally {
      if (--_interactiveChanges == 0) {
        _interactiveSettled!.complete();
        _interactiveSettled = null;
      }
    }
  }

  /// The SDK performs a second startup read to recover an expired token.
  /// Once interactive auth or token refresh starts, that read cannot restore
  /// a session captured earlier or replace the session currently in use.
  Future<String?> readRestorableSession(Future<String?> Function() read) async {
    if (_authMutationStarted) return null;
    final saved = await read();
    if (_authMutationStarted || saved == null) return null;
    final current = readSession();
    if (current == null) return saved;
    try {
      final previous = Session.fromJson(
        jsonDecode(saved) as Map<String, dynamic>,
      );
      return previous?.user.id == current.user.id ? saved : null;
    } catch (_) {
      return null;
    }
  }

  void _invalidate() {
    _authMutationStarted = true;
    _unverifiedSession = readSession();
    _localSettingsAllowed = false;
    reminder.invalidateOwner().ignore();
  }

  Future<void> _startRefresh(Session? session) async {
    _authMutationStarted = true;
    if (session == null) return;
    // A transport failure leaves this session in use. Keep its settings
    // available but block delivery proof until GoTrue supplies a new session.
    if (!identical(session, _unverifiedSession)) {
      _unverifiedSession = session;
      _localSettingsAllowed = true;
    }
    try {
      await reminder.suspendCountPublishing();
    } catch (_) {
      // The bounded native write must not prevent session refresh.
    }
  }

  void _finishRefresh(Session session) {
    if (!identical(session, _unverifiedSession) ||
        !identical(session, readSession())) {
      return;
    }
    _invalidate();
  }
}

/// Clear the local reminder owner before GoTrue can apply a refresh response
/// that replaces or revokes the session.
class RecallReminderAuthClient extends http.BaseClient {
  final http.Client _client;
  final RecallReminderAuth _auth;

  RecallReminderAuthClient(this._client, this._auth);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    if (!url.path.endsWith('/auth/v1/token') ||
        url.queryParameters['grant_type'] != 'refresh_token') {
      return _client.send(request);
    }

    final session = _auth.readSession();
    final refreshToken = _refreshToken(request);
    // GoTrue may retry an old token after another account has signed in.
    if (refreshToken == null ||
        (session != null && session.refreshToken != refreshToken)) {
      return _client.send(request);
    }

    await _auth._startRefresh(session);
    final response = await _client.send(request);
    final status = response.statusCode;
    final successful = status >= 200 && status < 300;
    if (!successful && (status < 400 || status >= 500)) return response;

    // A dropped body is still a transport error, even after 200 headers.
    // GoTrue retries it without changing the session.
    final body = await response.stream.toBytes();
    if (successful && !_hasSession(body)) {
      // GoTrue treats transport errors as retryable. A malformed 2xx can
      // otherwise look like a missing session and sign the owner out.
      throw http.ClientException('Invalid refresh response.');
    }
    if (session != null) _auth._finishRefresh(session);
    return http.StreamedResponse(
      Stream.value(body),
      status,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  String? _refreshToken(http.BaseRequest request) {
    if (request is! http.Request) return null;
    try {
      final body = jsonDecode(utf8.decode(request.bodyBytes));
      final token = body is Map<String, dynamic> ? body['refresh_token'] : null;
      return token is String && token.isNotEmpty ? token : null;
    } on FormatException {
      return null;
    }
  }

  bool _hasSession(List<int> body) {
    try {
      final json = jsonDecode(utf8.decode(body));
      return json is Map<String, dynamic> &&
          AuthResponse.fromJson(json).session?.accessToken.isNotEmpty == true;
    } catch (_) {
      return false;
    }
  }

  @override
  void close() => _client.close();
}
