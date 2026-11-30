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

enum _LocalReminderOwner { available, active }

/// A native reminder must forget its owner before GoTrue can change its
/// session. The auth stream alone arrives after that change.
class RecallReminderAuth {
  final StudyReminderController reminder;
  final Session? Function() readSession;

  int _interactiveChanges = 0;
  Completer<void>? _interactiveSettled;
  Session? _unverifiedSession;
  _LocalReminderOwner? _localOwner;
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
    } else {
      final unverified = identical(session, _unverifiedSession);
      final canUseLocalSettings = unverified
          ? _localOwner != null
          : session.isExpired;
      if (!canUseLocalSettings) return Future<void>.value();
      if (!unverified || _localOwner != _LocalReminderOwner.active) {
        // Load only this account's local settings. The controller generates
        // a marker that cannot match the saved session's delivery proof.
        reminder.invalidateOwner().ignore();
        _unverifiedSession = session;
        _localOwner = _LocalReminderOwner.active;
      }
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
    _localOwner = null;
    reminder.invalidateOwner().ignore();
  }

  void _startRefresh(Session? session) {
    _authMutationStarted = true;
    if (identical(session, _unverifiedSession) &&
        _localOwner == _LocalReminderOwner.active) {
      return;
    }
    _invalidate();
    if (session != null && _interactiveChanges == 0) {
      _localOwner = _LocalReminderOwner.available;
    }
  }

  void _finishRefresh(Session? session) {
    if (!identical(session, _unverifiedSession) ||
        !identical(session, readSession())) {
      return;
    }
    final localOwnerActive = _localOwner == _LocalReminderOwner.active;
    _localOwner = null;
    if (localOwnerActive) reminder.invalidateOwner().ignore();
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
    _auth._startRefresh(session);
    final response = await _client.send(request);
    if (response.statusCode >= 500) return response;

    // A dropped body is still a transport error, even after 200 headers.
    // GoTrue retries it without changing the session.
    final body = await response.stream.toBytes();
    _auth._finishRefresh(session);
    return http.StreamedResponse(
      Stream.value(body),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _client.close();
}
