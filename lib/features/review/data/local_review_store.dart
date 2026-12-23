import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/daily_review_event.dart';
import '../domain/study_day.dart';
import 'card_image_cache.dart';
import 'catch_up_state.dart';
import 'deck_count_snapshot.dart';
import 'local_review_preferences.dart';
import 'local_review_lock.dart';
import 'models.dart';

/// What the saved study queue should hold; see [LocalReviewStore.saveSnapshot].
typedef SavedQueue = ({
  List<DeckRow> decks,
  List<ReviewCard> queue,
  int? deckId,
  Set<int>? changedCardIds,
  String? countRestoredBy,
  int? globalDueCount,
  DateTime? globalDueUpdatedAt,
});

typedef SavedSnapshot = ({
  List<DeckRow> decks,
  List<ReviewCard> queue,
  int? globalDueCount,
  DateTime? globalDueUpdatedAt,
});

/// On-device persistence so Recall opens instantly and works offline:
///  - a snapshot of the last-loaded decks + study queue, and
///  - an append-only outbox of reviews done while offline (or that failed to
///    sync), replayed to Supabase when a drainer can reach it.
///
/// Supabase remains the source of truth; this cache is disposable.
///
/// Outbox mutations are serialized through [_withOutboxLock]: the flush now
/// runs behind the UI, so an enqueue (new rating) can arrive while a flush is
/// rewriting the list — unserialized, that read-modify-write race can
/// resurrect an already-sent review (double-apply) or drop a fresh one.
///
/// Note flags (bad-card reports) live in their own [_flagOutboxKey] list with
/// the same enqueue/read/remove shape as the review outbox, sharing the one
/// lock so a flag write never races a review write. They flush through a
/// separate loop in the controller so a flag delivery failure (e.g. the
/// note_flags table not existing yet) can never stall the review sync.
class LocalReviewStore {
  LocalReviewStore({bool? androidLocks})
    : _androidLocks = androidLocks ?? usesAndroidReviewLocks;

  final bool _androidLocks;
  final cardImages = CardImageCache();
  final _snapshotRevision = ValueNotifier<int>(0);

  ValueListenable<int> get snapshotRevision => _snapshotRevision;

  static const _snapshotKey = 'recall_snapshot_v1';
  static const _deckCountsKey = 'recall_deck_counts_v1';
  static const _dailyReviewsKey = 'recall_daily_reviews_v1';
  static const _outboxKey = 'recall_outbox_v1';
  static const _flagOutboxKey = 'flag_outbox_v1';
  static const _hiddenCardsKey = 'recall_hidden_cards_v1';
  static const _likedFlagsKey = 'recall_liked_flags_v1';
  static const catchUpKey = 'recall_catch_up_v1';
  static const remediationKey = 'recall_remediation_v1';
  static const installIdKey = 'recall_install_id_v1';
  static const _legacyOwnerClaimKey = 'recall_local_state_owner_v1';
  static const _ownerMigrationKey = 'recall_local_state_migrated_v1';
  static const maxDailyRemediations = 3;

  int _deckCountsRevision = 0;
  static Future<void>? _ownerMigrationTail;
  Future<SharedPreferences>? _prefsFuture;
  // A false native result or a proven quota refusal is a definite refusal; a
  // thrown call has unknown commit status. Contract B: a definite refusal is
  // never retained, replayed or sent, so the caller's fresh-ID redo is the
  // only copy that can ever persist. Its id is tombstoned here because its
  // optimistic cache value can survive in the shared cache, and an
  // acknowledgement merge must never persist it from there. A quota refusal's
  // cache value is also resynced in LocalReviewPreferences. Unknown appends
  // stay quarantined only in this Store and under the exact scoped key.
  final Map<String, List<Map<String, dynamic>>> _uncertainAppends = {};
  final Map<String, Set<Object>> _refusedIds = {};
  // Reviews whose removal by Undo threw and could not be checked. Each one
  // still counts as queued, at its old place, until a native read finds it
  // again or a later removal is confirmed.
  final Map<String, List<({int at, Map<String, dynamic> entry})>>
  _unsureRemovals = {};
  // A refused withdrawal shares its id with a still-durable hide. Exclude
  // only the rejected payload from ACK cache merges, never that hide's id.
  final Map<String, List<Map<String, dynamic>>> _refusedFlagWithdrawals = {};
  String? _installId;
  int _eventSequence = 0;
  String? _activeOwnerScope;
  bool _ownerAware = false;

  String? get activeOwnerScope => _activeOwnerScope;
  bool get ownerAware => _ownerAware;

  /// Whether [ownerId] is the account whose local namespace is active.
  ///
  /// The raw account id is never persisted. Callers use this check to bind
  /// asynchronous work to both the authenticated session and its hashed local
  /// namespace, so a delayed owner hand-off cannot send one account's outbox
  /// through another account's API session.
  bool isActiveOwner(String ownerId) =>
      _activeOwnerScope == _scopeForOwner(ownerId);

  /// Read native truth for exactly [keys]. Each operation still makes the
  /// same single native read, so a failed read surfaces exactly as before,
  /// but never ships unrelated values (such as card snapshots) to Dart.
  Future<LocalReviewPreferences> _prefsFor(Iterable<String> keys) async {
    final writer = await _writerPrefs;
    return LocalReviewPreferences.readSnapshot(writer, keys: keys);
  }

  /// Read every native preference. Only [clear] needs this, to find the
  /// per-deck snapshot keys it removes.
  Future<LocalReviewPreferences> get _allPrefs async {
    final writer = await _writerPrefs;
    return LocalReviewPreferences.readSnapshot(writer);
  }

  Future<SharedPreferences> get _writerPrefs {
    final cached = _prefsFuture;
    if (cached != null) return cached;
    final pending = SharedPreferences.getInstance();
    _prefsFuture = pending;
    pending.then<void>(
      (_) {},
      onError: (Object _) {
        // The plugin permits retrying initialization after a native read
        // failure. Retain successful/in-flight instances, but don't pin this
        // store to a failed Future for the rest of the app process.
        if (identical(_prefsFuture, pending)) _prefsFuture = null;
      },
    );
    return pending;
  }

  /// Random source for durable ids. `Random.secure()` can be unavailable on
  /// some embedders; uniqueness (not unpredictability) is what matters here,
  /// so a plain PRNG is an acceptable fallback.
  static final Random _random = () {
    try {
      return Random.secure();
    } on UnsupportedError {
      return Random();
    }
  }();

  /// This installation's stable identity, minted once and reused for the life
  /// of the install. It scopes durable event ids to one device so two devices
  /// studying the same collection can never mint the same id.
  ///
  /// Deliberately NOT cleared by [clear]: it identifies the device, not the
  /// user, and keeping it stable across sign-out preserves the uniqueness
  /// guarantee for reviews still queued from a previous session.
  Future<String> installId() {
    final cached = _installId;
    if (cached != null) return Future.value(cached);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([installIdKey]);
      var value = prefs.getString(installIdKey);
      if (value == null || value.isEmpty) {
        value = _token();
        await prefs.setString(installIdKey, value);
      }
      return _installId = value;
    });
  }

  /// A durable, globally unique id for one study action.
  ///
  /// Three parts, each covering a different collision: the install id
  /// separates devices, the counter separates actions within a run, and the
  /// random suffix separates runs. The suffix is what makes the id independent
  /// of the clock — the outbox outlives a restart while the counter resets, so
  /// a device whose clock rolled back would otherwise mint an id it had
  /// already used and the server would discard the review as a replay.
  Future<String> newEventId() async {
    final install = await installId();
    return '$install-${++_eventSequence}-${_token()}';
  }

  /// ~62 bits of entropy over a lowercase-alphanumeric alphabet.
  ///
  /// Deliberately built from small `nextInt` draws rather than shifted 32-bit
  /// integers: Recall also builds to web, where Dart ints are JS doubles and a
  /// `1 << 32` would silently collapse to 1 — every token would be identical
  /// on exactly the platform where this is hardest to notice.
  static String _token([int length = 12]) {
    const alphabet = '0123456789abcdefghijklmnopqrstuvwxyz';
    return String.fromCharCodes([
      for (var i = 0; i < length; i++)
        alphabet.codeUnitAt(_random.nextInt(alphabet.length)),
    ]);
  }

  Future<T> _withOutboxLock<T>(Future<T> Function() action) async =>
      withLocalReviewLock(
        await _writerPrefs,
        action,
        useAndroidLocks: _androidLocks,
      );

  Future<T?> withReviewDrain<T>(Future<T?> Function(ReviewDrainLease) action) =>
      withLocalReviewDrain(action, useAndroidLocks: _androidLocks);

  /// Resolve only the existing scoped outbox. A headless engine must never
  /// claim unscoped upgrade data or change the UI's active owner.
  static String reviewScopeForOwner(String ownerId) => _scopeForOwner(ownerId);

  static Future<T> _withOwnerMigrationLock<T>(Future<T> Function() action) {
    // Create the idle starting point in this caller's Zone. A completed static
    // Future can otherwise retain a drained Zone between Flutter tests.
    final predecessor = _ownerMigrationTail ?? Future<void>.value();
    final run = predecessor.then((_) => action());
    late final Future<void> tail;
    // Settle the caller's Future only after releasing the idle static tail.
    // A queued successor replaces it, so this run cannot clear that successor.
    final completed = run.then<T>(
      (value) {
        if (identical(_ownerMigrationTail, tail)) _ownerMigrationTail = null;
        return value;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_ownerMigrationTail, tail)) _ownerMigrationTail = null;
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    // Keep the queue live past failures without retaining its settled Future.
    tail = completed.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _ownerMigrationTail = tail;
    return completed;
  }

  /// Select the account namespace used by every cache and durable outbox.
  ///
  /// The first upgraded account claims durable legacy values. They are
  /// copied once, then left untouched as recovery evidence; later accounts can
  /// never inherit them. The install id deliberately remains device-scoped.
  Future<void> activateOwner(String ownerId) {
    if (ownerId.trim().isEmpty) {
      return Future.error(ArgumentError.value(ownerId, 'ownerId'));
    }
    final scope = _scopeForOwner(ownerId);
    final migrationKey = '$_ownerMigrationKey:$scope';
    const migratedBases = [
      _outboxKey,
      _flagOutboxKey,
      catchUpKey,
      remediationKey,
    ];
    return _withOutboxLock(
      () => _withOwnerMigrationLock(() async {
        final prefs = await _prefsFor([
          _legacyOwnerClaimKey,
          migrationKey,
          for (final base in migratedBases) ...[base, _scopedKey(base, scope)],
        ]);
        // The isolated view reads persisted values without reloading the
        // shared settings cache. It includes only acknowledged writes here.
        final claimed = prefs.getString(_legacyOwnerClaimKey);
        if (claimed == null) {
          if (!await prefs.setString(_legacyOwnerClaimKey, scope)) {
            throw LocalOutboxWriteException(_legacyOwnerClaimKey);
          }
        }
        final ownerClaim = claimed ?? scope;
        // Disposable queues are never part of the durable account migration.
        if (ownerClaim == scope) await _readSnapshot(_snapshotKey);
        await _readSnapshot(_scopedKey(_snapshotKey, scope));
        if (ownerClaim == scope && prefs.getBool(migrationKey) != true) {
          for (final base in migratedBases) {
            final legacy = prefs.getString(base);
            final scoped = _scopedKey(base, scope);
            if (legacy != null && prefs.getString(scoped) == null) {
              if (!await prefs.setString(scoped, legacy)) {
                throw LocalOutboxWriteException(scoped);
              }
            }
          }
          if (!await prefs.setBool(migrationKey, true)) {
            throw LocalOutboxWriteException(migrationKey);
          }
        }
        _ownerAware = true;
        _activeOwnerScope = scope;
        cardImages.activate(scope);
      }),
    );
  }

  Future<void> releaseOwner() async {
    final imageRelease = await _withOutboxLock(() async {
      _ownerAware = true;
      _activeOwnerScope = null;
      return (finished: cardImages.release());
    });
    await imageRelease.finished;
  }

  String _storageKey(String base, {String? ownerScope}) {
    final scope = ownerScope ?? _activeOwnerScope;
    if (scope != null) return _scopedKey(base, scope);
    if (_ownerAware) {
      throw StateError('Recall local state has no active owner.');
    }
    return base;
  }

  static String _scopedKey(String base, String scope) => '$base:owner:$scope';

  static String _scopeForOwner(String ownerId) =>
      sha256.convert(utf8.encode(ownerId)).toString().substring(0, 24);

  // Only the foreground store writes the study cache. Reuse its last
  // acknowledged value on a rating instead of transferring all card HTML
  // over the native channel again. A different writer invalidates this.
  String? _acknowledgedSnapshot;
  Set<int>? _acknowledgedCardIds;

  Future<void> saveSnapshot({
    required List<DeckRow> decks,
    required List<ReviewCard> queue,
    int? deckId,
    Set<int>? changedCardIds,
    int? globalDueCount,
    DateTime? globalDueUpdatedAt,
    bool Function()? canWrite,
  }) async {
    final key = _storageKey(_snapshotKey);
    await _withOutboxLock(
      () => _writeSnapshot(key, (
        decks: decks,
        queue: queue,
        deckId: deckId,
        changedCardIds: changedCardIds,
        countRestoredBy: null,
        globalDueCount: globalDueCount,
        globalDueUpdatedAt: globalDueUpdatedAt,
      ), canWrite: canWrite),
    );
  }

  /// Runs inside the outbox lock. Also returns the saved queue it replaced.
  Future<({bool written, String? prior})> _writeSnapshot(
    String key,
    SavedQueue saved, {
    bool allowPatch = false,
    bool Function()? canWrite,
  }) async {
    final changedCardIds = saved.changedCardIds;
    final deckId = saved.deckId;
    final writer = await _writerPrefs;
    final cached = writer.getString(key);
    final local = changedCardIds != null;
    final reuse =
        local && cached != null && identical(cached, _acknowledgedSnapshot);
    final prior = reuse ? cached : await _readSnapshot(key);
    if (canWrite != null && !canWrite()) return (written: false, prior: prior);
    // A refresh replaces its whole scope, including omitted cards.
    // Local ratings and Undo replace only the affected IDs. Keep the
    // session order for restored cards, followed by untouched decks.
    final retained = <int, ReviewCard>{};
    if (prior != null && (local || deckId != null)) {
      for (final card in _cards(jsonDecode(prior))) {
        if ((deckId != null && card.deckId != deckId) ||
            (local && !changedCardIds.contains(card.id))) {
          retained[card.id] = card;
        }
      }
    }
    final cards = <int, ReviewCard>{};
    for (final card in saved.queue) {
      if (!local || prior == null || changedCardIds.contains(card.id)) {
        retained.remove(card.id);
        cards[card.id] = card;
      } else if (retained.remove(card.id) case final cached?) {
        cards[card.id] = cached;
      }
    }
    cards.addAll(retained);
    // The outbox can advance even when every queue write fails. Record
    // exactly which reductions this aggregate already incorporates.
    final counted = <String>[];
    if (saved.globalDueCount != null) {
      final outbox = key.replaceFirst(_snapshotKey, _outboxKey);
      final pending = _readOutbox(await _prefsFor([outbox]), outbox);
      if (canWrite != null && !canWrite()) {
        return (written: false, prior: prior);
      }
      for (final entry in pending) {
        final id = entry['client_id'];
        if (id is String &&
            id != saved.countRestoredBy &&
            entry['reduced_global_due'] == true) {
          counted.add(id);
        }
      }
    }
    final written = await _putSnapshot(
      key,
      jsonEncode({
        'unified': true,
        'savedAt': DateTime.now().toUtc().toIso8601String(),
        'globalDueCount': saved.globalDueCount,
        if (counted.isNotEmpty) 'countedReviews': counted,
        if (saved.countRestoredBy != null)
          'countRestoredBy': saved.countRestoredBy,
        'globalDueUpdatedAt': saved.globalDueUpdatedAt
            ?.toUtc()
            .toIso8601String(),
        'decks': [for (final d in saved.decks) d.toJson()],
        'queue': [for (final c in cards.values) c.toJson()],
      }),
      allowPatch: allowPatch,
    );
    if (written && _acknowledgedSnapshot != null) {
      _acknowledgedCardIds = cards.keys.toSet();
    }
    return (written: written, prior: prior);
  }

  // A refused queue write must not cost the user Undo. Keep an alternate
  // copy only on failure, tied to the exact native value it supersedes.
  // A later successful save wins even if cleanup is interrupted.
  static String _undoKey(String key) =>
      key.replaceFirst(_snapshotKey, 'recall_undo_cards_v1');

  static String _recoveryKey(String key) =>
      key.replaceFirst(_snapshotKey, 'recall_queue_recovery_v1');
  static String _fingerprint(String? raw) =>
      raw == null ? 'absent' : sha256.convert(utf8.encode(raw)).toString();

  // If storage refuses both full copies, keep only schedule changes and
  // order against the exact durable base. Recompute from that base each
  // time, so several Undos compose and a fresh server save supersedes them.
  Future<bool> _saveQueueChanges(String key, String raw) async {
    final prefs = await _prefsFor([key, _recoveryKey(key), _undoKey(key)]);
    final base = await _baseSnapshot(key, prefs, false);
    final existing = base == null
        ? null
        : jsonDecode(base) as Map<String, dynamic>;
    final target = jsonDecode(raw) as Map<String, dynamic>;
    final before = {
      for (final row in existing?['queue'] ?? const []) row['id']: row,
    };
    final rows = target.remove('queue') as List;
    final changed = [
      for (final row in rows)
        if (!_sameJsonValue(row, before[row['id']])) row,
    ];
    if (changed.isEmpty &&
        before.length == rows.length &&
        existing?['globalDueCount'] == target['globalDueCount'] &&
        prefs.getString(_undoKey(key)) == null &&
        existing != null) {
      return true;
    }
    _acknowledgedSnapshot = null;
    final stored = await prefs.setString(
      _undoKey(key),
      jsonEncode({
        ...target,
        'base': _fingerprint(base),
        'order': [for (final row in rows) row['id']],
        'cards': changed,
      }),
    );
    if (stored) _snapshotRevision.value++;
    return stored;
  }

  Future<bool> _putSnapshot(
    String key,
    String raw, {
    bool allowPatch = false,
  }) async {
    final writer = await _writerPrefs;
    final prefs = LocalReviewPreferences.writeOnly(writer);
    final recovery = _recoveryKey(key);
    var written = false;
    try {
      written = await prefs.setString(key, raw);
    } catch (_) {
      // An exception can also mean the acknowledgement was lost.
    }
    if (!written) {
      _acknowledgedSnapshot = null;
      final native = (await _prefsFor([key])).getString(key);
      if (native != raw) {
        try {
          written = await prefs.setString(
            recovery,
            jsonEncode({'replaces': _fingerprint(native), 'value': raw}),
          );
        } catch (_) {
          if (!allowPatch) rethrow;
        }
        if (!written) return allowPatch && await _saveQueueChanges(key, raw);
        _snapshotRevision.value++;
        return true;
      }
    }
    _acknowledgedCardIds = null;
    _acknowledgedSnapshot = raw;
    _snapshotRevision.value++;
    for (final obsolete in [recovery, _undoKey(key)]) {
      if (!writer.containsKey(obsolete)) continue;
      try {
        await prefs.remove(obsolete);
      } catch (_) {
        // The fingerprint already invalidates the stale copy.
      }
    }
    return true;
  }

  static Iterable<ReviewCard> _cards(Map<String, dynamic> snapshot) =>
      (snapshot['queue'] as List).cast<Map<String, dynamic>>().map(
        ReviewCard.fromJson,
      );

  // An omitted card may already have graduated. Old queues cannot tell us
  // why it disappeared, so only an online refresh can seed the new cache.
  // Foreground callers hold the outbox lock. Never clear durable reviews.
  Future<String?> _readSnapshot(String key, {bool discardLegacy = true}) async {
    final recovery = _recoveryKey(key);
    final prefs = await _prefsFor([key, recovery, _undoKey(key)]);
    final base = await _baseSnapshot(key, prefs, discardLegacy);
    final patch = prefs.getString(_undoKey(key));
    if (patch == null) return base;
    try {
      final delta = jsonDecode(patch) as Map<String, dynamic>;
      if (delta.remove('base') != _fingerprint(base)) return base;
      final cards = <int, dynamic>{
        if (base != null)
          for (final card in jsonDecode(base)['queue'] as List)
            card['id']: card,
        for (final card in delta.remove('cards') as List) card['id']: card,
      };
      delta['queue'] = [
        for (final id in delta.remove('order') as List) cards[id]!,
      ];
      return jsonEncode(delta);
    } on FormatException {
      return base;
    } on TypeError {
      return base;
    }
  }

  Future<String?> _baseSnapshot(
    String key,
    LocalReviewPreferences prefs,
    bool discardLegacy,
  ) async {
    final recovery = _recoveryKey(key);
    if (discardLegacy) {
      final writer = await _writerPrefs;
      for (final old in writer.getKeys()) {
        if (old == '$key:current' || old.startsWith('$key:deck:')) {
          await prefs.remove(old);
        }
      }
    }
    final raw = prefs.getString(key);
    if (prefs.getString(recovery) case final backup?) {
      try {
        if (jsonDecode(backup) case {
          'replaces': final String digest,
          'value': final String value,
        }) {
          if (digest == _fingerprint(raw)) {
            if (jsonDecode(value) case {'unified': true}) return value;
          }
        }
      } on FormatException {
        // A damaged alternate copy cannot displace the primary.
      }
    }
    if (raw == null) return null;
    try {
      final snapshot = jsonDecode(raw);
      if (snapshot is Map && snapshot['unified'] == true) return raw;
    } on FormatException {
      // A damaged queue is also disposable.
    }
    if (discardLegacy) await prefs.remove(key);
    return null;
  }

  Future<List<String>> searchSnapshots(String ownerId) async {
    if (!isActiveOwner(ownerId)) return const [];
    final key = _storageKey(_snapshotKey);
    final raw = await _withOutboxLock(() => _readSnapshot(key));
    if (!isActiveOwner(ownerId) || raw == null) return const [];
    return [raw];
  }

  // Project unrecorded reductions on read. Delivery makes the same
  // projection durable before draining the events, including partial sends.
  Future<Map<String, dynamic>?> _visibleSnapshot(
    String key, {
    bool discardLegacy = true,
  }) async {
    final raw = await _readSnapshot(key, discardLegacy: discardLegacy);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['globalDueCount'] == null) return data;
    final outbox = key.replaceFirst(_snapshotKey, _outboxKey);
    final pending = _readOutbox(await _prefsFor([outbox]), outbox);
    _settleCount(data, pending);
    return data;
  }

  bool _settleCount(
    Map<String, dynamic> data,
    Iterable<Map<String, dynamic>> entries,
  ) {
    final count = data['globalDueCount'];
    if (count is! int) return false;
    final counted = {...?data['countedReviews'] as List?};
    final before = counted.length;
    for (final entry in entries) {
      final id = entry['client_id'];
      if (id is! String) continue;
      if (entry['reduced_global_due'] == true ||
          id == data['countRestoredBy']) {
        counted.add(id);
      }
    }
    if (before == counted.length) return false;
    data['countedReviews'] = counted.toList();
    data['globalDueCount'] = max(0, count - (counted.length - before));
    return true;
  }

  /// The headless reminder must not activate an owner or migrate data.
  Future<({int? count, DateTime? updatedAt})?> latestReminderSnapshot(
    String ownerId,
  ) async {
    final key = _storageKey(_snapshotKey, ownerScope: _scopeForOwner(ownerId));
    final value = await _visibleSnapshot(key, discardLegacy: false);
    if (value == null) return null;
    return (
      count: value['globalDueCount'] as int?,
      updatedAt: DateTime.tryParse(
        value['globalDueUpdatedAt'] as String? ?? '',
      ),
    );
  }

  Future<SavedSnapshot?> loadSnapshot({int? deckId}) async {
    final key = _storageKey(_snapshotKey);
    try {
      final m = await _withOutboxLock(() => _visibleSnapshot(key));
      if (m == null) return null;
      return (
        decks: [
          for (final d in (m['decks'] as List))
            DeckRow.fromJson(Map<String, dynamic>.from(d as Map)),
        ],
        queue: [
          for (final card in _cards(m))
            if (deckId == null || card.deckId == deckId) card,
        ],
        globalDueCount: (m['globalDueCount'] as num?)?.toInt(),
        globalDueUpdatedAt: m['globalDueUpdatedAt'] == null
            ? null
            : DateTime.tryParse(m['globalDueUpdatedAt'] as String),
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Capture both local inputs without making a parked review block refresh.
  /// An aggregate cannot tell whether an attempted review reached the server.
  Future<({String? baseline, String? outbox, int revision})?>
  deckCountsRefreshBoundary({required String? ownerScope}) {
    final key = _storageKey(_deckCountsKey, ownerScope: ownerScope);
    final outboxKey = _storageKey(_outboxKey, ownerScope: ownerScope);
    final revision = _deckCountsRevision;
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key, outboxKey]);
      if (revision != _deckCountsRevision) return null;
      return (
        baseline: prefs.getString(key),
        outbox: prefs.getString(outboxKey),
        revision: revision,
      );
    });
  }

  /// Accept aggregates only if no review crossed the network read. The token
  /// also detects ACKs from another Store when a persisted baseline exists.
  Future<Map<int, ({int due, int neu})>?> saveDeckCounts(
    Map<int, ({int due, int neu})> counts, {
    required DateTime fetchedAt,
    required String? ownerScope,
    required bool Function() canWrite,
    required ({String? baseline, String? outbox, int revision}) boundary,
  }) {
    final key = _storageKey(_deckCountsKey, ownerScope: ownerScope);
    final outboxKey = _storageKey(_outboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key, outboxKey]);
      if (!canWrite() ||
          boundary.revision != _deckCountsRevision ||
          boundary.baseline != prefs.getString(key) ||
          boundary.outbox != prefs.getString(outboxKey)) {
        return null;
      }
      final pending = _readOutbox(prefs, outboxKey);
      final uniqueIds = uniqueDeliveryIds(pending, legacyReviews: true);
      final snapshot = DeckCountSnapshot(
        Map.of(counts),
        fetchedAt,
        uncertain: {
          // Only a unique, never-sent review is certainly absent from the server
          // response. Attempted reviews (including parked refusals) and stuck
          // identities must not subtract from fresh truth. Their later ACK must
          // invalidate this uncertain baseline instead of claiming coverage.
          for (final entry in pending)
            if ((entry['delivery_attempted'] != false ||
                    !uniqueIds.contains(reviewDeliveryId(entry))) &&
                entry['card_id'] is int)
              entry['card_id'] as int,
        },
      );
      // Persist the server baseline and exclusions, leaving the unsent overlay
      // reversible by Undo. A failed disposable write cannot hide fresh truth.
      try {
        await prefs.setString(key, snapshot.encode());
      } catch (_) {
        /* Disposable cache. */
      }
      snapshot.subtract(pending);
      return snapshot.counts;
    });
  }

  /// Read the baseline and pending overlay in the same local lock. Settled
  /// cards are already reflected in the baseline, even if an ACK removal failed.
  Future<({Map<int, ({int due, int neu})> counts, DateTime fetchedAt})?>
  loadDeckCounts({required String? ownerScope}) {
    final key = _storageKey(_deckCountsKey, ownerScope: ownerScope);
    final outboxKey = _storageKey(_outboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key, outboxKey]);
      final snapshot = DeckCountSnapshot.decode(prefs.getString(key));
      if (snapshot == null) return null;
      snapshot.subtract(_readOutbox(prefs, outboxKey));
      return (counts: snapshot.counts, fetchedAt: snapshot.fetchedAt);
    });
  }

  /// Preserve offline count coverage when possible, independently of the
  /// durable ACK removal. If settlement fails, discard the disposable baseline
  /// rather than retaining confirmed reviews or restoring their old counts.
  Future<void> _settleDeckCounts(
    Iterable<Map<String, dynamic>> acknowledged, {
    required String key,
  }) async {
    _deckCountsRevision++;
    try {
      final prefs = await _prefsFor([key]);
      final snapshot = DeckCountSnapshot.decode(prefs.getString(key));
      if (snapshot == null) return;
      // The aggregate cannot prove whether these reviews landed before or
      // after it was fetched. Neither skipping nor subtracting is safe now.
      if (!acknowledged.any(
        (entry) => snapshot.uncertain.contains(entry['card_id']),
      )) {
        snapshot.subtract(acknowledged);
        if (await prefs.setString(key, snapshot.encode())) return;
      }
    } catch (_) {
      /* Count storage cannot hold up an outbox ACK. */
    }
    try {
      await LocalReviewPreferences.writeOnly(await _writerPrefs).remove(key);
    } catch (_) {
      /* Best-effort invalidation of disposable storage. */
    }
  }

  /// Disposable, account-scoped review identities for offline restarts. Pending
  /// reviews remain in their outbox. Merge before ACK removal so a delivered
  /// review survives a crash even if the next history fetch has not returned.
  Future<List<DailyReviewEvent>> dailyReviewEvents({
    required DateTime now,
    Iterable<DailyReviewEvent> merge = const [],
    bool replaceCloud = false,
    bool requirePersistence = false,
    bool includePending = true,
    String? ownerScope,
  }) {
    final key = _storageKey(_dailyReviewsKey, ownerScope: ownerScope);
    final outboxKey = _storageKey(_outboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final day = StudyDay.window(now);
      final events = <String, DailyReviewEvent>{};
      try {
        final raw = jsonDecode(prefs.getString(key) ?? '[]') as List;
        for (final item in raw) {
          final event = DailyReviewEvent.decode(
            Map<String, dynamic>.from(item as Map),
          );
          if (event != null &&
              day.contains(event.at) &&
              (!replaceCloud || event.awaitingHistory)) {
            events[event.key] = event;
          }
        }
      } catch (_) {
        // This is a rebuildable read cache; never touch the durable outbox.
      }
      for (final event in merge) {
        if (day.contains(event.at)) events[event.key] = event;
      }
      if (merge.isNotEmpty || replaceCloud) {
        try {
          if (!await prefs.setString(
            key,
            jsonEncode([for (final event in events.values) event.toJson()]),
          )) {
            throw LocalOutboxWriteException(key);
          }
        } catch (_) {
          if (requirePersistence) rethrow;
        }
      }
      // Read the pending side under the same ACK/Undo lock as the cache.
      // A transfer between these sources can never leave a gap in the total.
      if (includePending) {
        final pendingPrefs = await _prefsFor([outboxKey]);
        for (final row in _readOutbox(pendingPrefs, outboxKey)) {
          final event = DailyReviewEvent.fromPending(row);
          if (event != null && day.contains(event.at)) {
            events[event.key] = event;
          }
        }
      }
      return events.values.toList();
    });
  }

  /// Append one review; returns the new pending count so the caller can
  /// update its badge without re-reading + re-decoding the whole outbox.
  Future<int> enqueueReview(
    Map<String, dynamic> entry, {
    String? ownerScope,
    bool Function()? canWrite,
  }) {
    final key = _storageKey(_outboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readOutbox(prefs, key);
      // A producer may lose its session while waiting for another local write.
      // Cancel only before append; an already durable event is never removed.
      if (canWrite != null && !canWrite()) return list.length;
      _deckCountsRevision++;
      return _appendProducer(prefs, key, list, {
        ...entry,
        'delivery_attempted': entry['delivery_attempted'] ?? false,
      });
    });
  }

  /// Read the queued reviews. Serialized through the outbox lock so a flush
  /// starting right after an undo's [removeEntry] can never read the stale
  /// pre-removal list and deliver a review the user just took back.
  Future<List<Map<String, dynamic>>> outbox({String? ownerScope}) {
    final key = _storageKey(_outboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      return _readOutbox(prefs, key);
    });
  }

  /// Durably close the local Undo window before sending, including attempts
  /// whose response may be lost. Every copy shares one server identity, so
  /// mark them together. Serialized with removal so only one wins.
  Future<bool> markReviewAttempted(Object clientId, {String? ownerScope}) {
    final key = _storageKey(_outboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readOutbox(prefs, key);
      var found = false;
      for (final entry in list) {
        if (entry['client_id'] == clientId) {
          entry['delivery_attempted'] = true;
          found = true;
        }
      }
      if (!found) return false;
      await _writeList(prefs, key, list);
      _dropPendingId(key, clientId);
      return true;
    });
  }

  /// [markReviewAttempted] for many reviews in one read and one native write,
  /// so a drain no longer rewrites the whole outbox once per review. Every
  /// queued copy of a listed id is marked. Returns the ids still queued and
  /// now durably attempted; an absent id (already removed) is left out, and a
  /// failed write throws like the single mark.
  Future<Set<Object>> markReviewsAttempted(
    Iterable<Object> clientIds, {
    String? ownerScope,
  }) {
    final key = _storageKey(_outboxKey, ownerScope: ownerScope);
    final wanted = {...clientIds};
    if (wanted.isEmpty) return Future.value(<Object>{});
    return _withOutboxLock(() async {
      final marked = <Object>{};
      final prefs = await _prefsFor([key]);
      final list = _readOutbox(prefs, key);
      for (final entry in list) {
        final id = entry['client_id'];
        if (id != null && wanted.contains(id)) {
          entry['delivery_attempted'] = true;
          marked.add(id);
        }
      }
      if (marked.isEmpty) return marked;
      await _writeList(prefs, key, list);
      for (final id in marked) {
        _dropPendingId(key, id);
      }
      return marked;
    });
  }

  /// Drain only captured reviews whose server acknowledgement returned.
  /// Fresh native state may already have lost these ids in another tab; its
  /// next queued action must never be removed in their place. Unidentified or
  /// conflicting records remain queued rather than guessing by count.
  Future<int> removeAcknowledgedReviews(
    Iterable<Map<String, dynamic>> acknowledged, {
    String? ownerScope,
  }) => _removeAcknowledged(
    _storageKey(_outboxKey, ownerScope: ownerScope),
    acknowledged,
    legacyReviews: true,
    snapshotKey: _storageKey(_snapshotKey, ownerScope: ownerScope),
    deckCountsKey: _storageKey(_deckCountsKey, ownerScope: ownerScope),
  );

  /// Flag delivery uses the same identity guard in its separate owner outbox.
  Future<int> removeAcknowledgedFlags(
    Iterable<Map<String, dynamic>> acknowledged, {
    String? ownerScope,
  }) => _removeAcknowledged(
    _storageKey(_flagOutboxKey, ownerScope: ownerScope),
    acknowledged,
    hiddenKey: _storageKey(_hiddenCardsKey, ownerScope: ownerScope),
  );

  Future<int> _removeAcknowledged(
    String key,
    Iterable<Map<String, dynamic>> acknowledged, {
    bool legacyReviews = false,
    String? deckCountsKey,
    String? hiddenKey,
    String? snapshotKey,
  }) {
    final captured = [
      for (final entry in acknowledged) Map<String, dynamic>.from(entry),
    ];
    final uniqueAcknowledgedIds = uniqueDeliveryIds(
      captured,
      legacyReviews: legacyReviews,
    );
    final byId = {
      for (final entry in captured)
        if (uniqueAcknowledgedIds.contains(_deliveryId(entry, legacyReviews)))
          _deliveryId(entry, legacyReviews) as Object: entry,
    };
    return _withOutboxLock(() async {
      final writer = await _writerPrefs;
      // Read persisted truth independently, then capture the current same-key
      // cache. Never reload another producer's unacknowledged edits away.
      final nativeView = await LocalReviewPreferences.readSnapshot(
        writer,
        keys: [key, ?hiddenKey],
      );
      final native = _decodeList(nativeView.getString(key), key);
      final refusedWithdrawals = _refusedFlagWithdrawals[key] ?? const [];
      // Native truth can prove that another session later committed the same
      // withdrawal. That durable payload must retain its normal ACK protection.
      // On Android another engine may already have removed an acknowledged
      // review from native storage. A stale isolate cache must never add it
      // back. Uncertain appends are tracked separately and still reconciled
      // from native truth; an unconfirmed cache write cannot authorize replay.
      final cached = [
        if (!legacyReviews || !_androidLocks)
          for (final entry in _decodeList(writer.getString(key), key))
            if (!refusedWithdrawals.any(
                  (refused) => _sameAcknowledgedPayload(entry, refused),
                ) ||
                native.any(
                  (durable) => _sameAcknowledgedPayload(entry, durable),
                ))
              entry,
      ];
      // A conflicting payload in either view removes deletion authority for
      // that identity. Identical copies still denote one idempotent event.
      final uniqueIds = uniqueDeliveryIds([
        ...native,
        ...cached,
      ], legacyReviews: legacyReviews);
      List<Map<String, dynamic>> retained(List<Map<String, dynamic>> rows) => [
        for (final entry in rows)
          if (!uniqueIds.contains(_deliveryId(entry, legacyReviews)) ||
              byId[_deliveryId(entry, legacyReviews)] == null ||
              !_sameAcknowledgedPayload(
                entry,
                byId[_deliveryId(entry, legacyReviews)]!,
              ))
            entry,
      ];
      final nativeRemaining = retained(native);
      final cachedAcknowledged = retained(cached);
      final cachedRemaining = [
        for (final entry in cachedAcknowledged)
          // A definite refusal never committed: even a stale shared-cache copy
          // must not be merged into native truth, or a fresh-ID retry would
          // later submit both ratings for the same card.
          if (_refusedIds[key]?.contains(_deliveryId(entry, legacyReviews)) !=
              true)
            entry,
      ];
      final remaining = _mergeUnacknowledged(
        nativeRemaining,
        cachedRemaining,
        legacyReviews: legacyReviews,
      );
      // Even an already-empty native view needs an acknowledged cache write
      // when its exact server-accepted action survived a refused eager setter.
      // No matching positive server ACK grants no new write authority, and a
      // refusal tombstone alone never writes.
      if (nativeRemaining.length != native.length ||
          cachedAcknowledged.length != cached.length) {
        if (snapshotKey != null && nativeRemaining.length != native.length) {
          final retained = nativeRemaining.toSet();
          await _settleReviewedCards(
            snapshotKey,
            native.where((row) => !retained.contains(row)),
          );
        }
        if (deckCountsKey != null) {
          final retainedNative = nativeRemaining.toSet();
          final settledCards = {
            for (final entry in native)
              if (!retainedNative.contains(entry)) entry['card_id'],
          };
          await _settleDeckCounts(
            // Use each card's earliest pending metadata, even when a later
            // review of that same card is the one acknowledged this pass.
            native.where((entry) => settledCards.contains(entry['card_id'])),
            key: deckCountsKey,
          );
        }
        // The outbox covers a failed hidden-cache write until this ACK.
        // Persist only the exact operations being drained, under the same
        // owner lock. A crash or refusal leaves the outbox overlay intact.
        if (hiddenKey != null && nativeRemaining.length != native.length) {
          final before = _readHidden(nativeView, hiddenKey);
          final retainedNative = nativeRemaining.toSet();
          final after = applyPendingFlagOps(
            before,
            native.where((entry) => !retainedNative.contains(entry)),
          );
          if (!setEquals(before, after)) {
            await _writeHidden(nativeView, hiddenKey, after);
          }
        }
        await _writeList(nativeView, key, remaining);
        _refusedFlagWithdrawals.remove(key);
      }
      // The server accepted these exact actions, so no uncertain copy of them
      // may remain pending. A failed write above keeps them.
      _settleAcknowledgedPending(key, byId, legacyReviews);
      return remaining.length;
    });
  }

  /// A crash after preparing Undo but before removing the rating leaves
  /// the earlier card covered by its outbox entry. Delivery must replace
  /// that cover before draining the entry, even on a background restart.
  Future<void> _settleReviewedCards(
    String key,
    Iterable<Map<String, dynamic>> delivered,
  ) async {
    final latest = <int, Map<String, dynamic>>{};
    for (final entry in delivered) {
      final id = entry['card_id'];
      final at = DateTime.tryParse('${entry['last_review']}');
      if (id is! int || at == null || entry['guid'] == null) continue;
      final previous = latest[id];
      if (previous == null ||
          at.isAfter(DateTime.parse(previous['last_review']))) {
        latest[id] = entry;
      }
    }
    if (latest.isEmpty) return;
    final writer = await _writerPrefs;
    final cached = writer.getString(key);
    final reuse = cached != null && identical(cached, _acknowledgedSnapshot);
    final ids = _acknowledgedCardIds;
    // Normally rating already removed these cards. Avoid decoding an entire
    // study queue on every delivery in a live session.
    if (reuse &&
        ids != null &&
        !latest.keys.any(ids.contains) &&
        !cached.contains('"countRestoredBy"')) {
      return;
    }
    final raw = reuse ? cached : await _readSnapshot(key, discardLegacy: false);
    if (raw == null) return;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['queue'] is! List) return;
    final queue = <dynamic>[];
    var changed = _settleCount(data, delivered);
    for (final card in data['queue'] as List) {
      final entry = card is Map ? latest[card['id']] : null;
      if (entry == null || card['guid'] != entry['guid']) {
        queue.add(card);
        continue;
      }
      final prior = DateTime.tryParse('${card['last_review']}');
      if (prior != null &&
          !prior.isBefore(DateTime.parse(entry['last_review']))) {
        queue.add(card);
        continue;
      }
      changed = true;
      if (entry['state'] == 1 || entry['state'] == 3) {
        queue.add({
          ...Map<String, dynamic>.from(card),
          for (final field in const [
            'stability',
            'difficulty',
            'due',
            'state',
            'reps',
            'lapses',
            'last_review',
            'cloud_seen',
          ])
            if (entry.containsKey(field)) field: entry[field],
          'content_revalidation_pending':
              card['content_revalidation_pending'] == true &&
              entry['rating'] == 1,
        });
      }
    }
    if (!changed) return;
    data['queue'] = queue;
    if (!await _putSnapshot(key, jsonEncode(data), allowPatch: true)) {
      throw LocalOutboxWriteException(key);
    }
  }

  void _settleAcknowledgedPending(
    String key,
    Map<Object, Map<String, dynamic>> acknowledged,
    bool legacyReviews,
  ) {
    final entries = _uncertainAppends[key];
    entries?.removeWhere((e) {
      final id = _deliveryId(e, legacyReviews);
      final ack = id == null ? null : acknowledged[id];
      return ack != null && _sameAcknowledgedPayload(e, ack);
    });
    if (entries?.isEmpty ?? false) _uncertainAppends.remove(key);
  }

  static List<Map<String, dynamic>> _mergeUnacknowledged(
    List<Map<String, dynamic>> native,
    List<Map<String, dynamic>> cached, {
    required bool legacyReviews,
  }) {
    final merged = [...native];
    final available = <Object?, List<int>>{};
    for (var index = 0; index < native.length; index++) {
      available
          .putIfAbsent(_deliveryId(native[index], legacyReviews), () => [])
          .add(index);
    }
    final matched = <int>{};
    for (final entry in cached) {
      final candidates = available[_deliveryId(entry, legacyReviews)] ?? [];
      int? match;
      for (final index in candidates) {
        if (!matched.contains(index) &&
            _sameAcknowledgedPayload(merged[index], entry)) {
          match = index;
          break;
        }
      }
      if (match == null) {
        merged.add(entry); // Cache-only refusals and all conflicts survive.
        continue;
      }
      matched.add(match);
      // Match copies one-for-one so excess duplicates from either view survive.
      // A durable attempt or unknown old marker must never turn into fresh Undo.
      final current = merged[match];
      if (current['delivery_attempted'] == true ||
          entry['delivery_attempted'] == true) {
        merged[match] = {...current, 'delivery_attempted': true};
      } else if (current['delivery_attempted'] == false &&
          entry['delivery_attempted'] != false) {
        merged[match] = {...current}..remove('delivery_attempted');
        if (entry.containsKey('delivery_attempted')) {
          merged[match]['delivery_attempted'] = entry['delivery_attempted'];
        }
      }
    }
    return merged;
  }

  /// A local-only identity for the exact legacy backend deduplication tuple.
  /// Never persist it or add a client id: the API must keep its original legacy
  /// lookup instead of sending an old rating as a fresh RPC event.
  static Object? reviewDeliveryId(Map<String, dynamic> entry) {
    final clientId = entry['client_id'];
    if (clientId != null) {
      return _hasStableDeliveryId(clientId) ? clientId : null;
    }
    final cardId = entry['card_id'];
    final device = entry['device'];
    final raw = entry['last_review'];
    if (cardId is! int ||
        cardId <= 0 ||
        device is! String ||
        device.trim().isEmpty ||
        raw is! String) {
      return null;
    }
    // Original pre-client-id producers serialized a UTC ISO rating instant.
    // Reject date-only values and calendar overflow accepted by DateTime.parse.
    final match = _legacyRatingAt.firstMatch(raw);
    final timestamp = DateTime.tryParse(raw);
    if (match == null ||
        timestamp == null ||
        !timestamp.isUtc ||
        timestamp.year != int.parse(match[1]!) ||
        timestamp.month != int.parse(match[2]!) ||
        timestamp.day != int.parse(match[3]!) ||
        timestamp.hour != int.parse(match[4]!) ||
        timestamp.minute != int.parse(match[5]!) ||
        timestamp.second != int.parse(match[6]!)) {
      return null;
    }
    return (legacyReviewCardId: cardId, ratingAt: timestamp, device: device);
  }

  static final _legacyRatingAt = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,6})?Z$',
  );

  static Object? _deliveryId(Map<String, dynamic> entry, bool legacyReviews) {
    if (legacyReviews) return reviewDeliveryId(entry);
    final id = entry['client_id'];
    return _hasStableDeliveryId(id) ? id : null;
  }

  /// Identities with one immutable payload in this captured batch. Identical
  /// copies represent the same idempotent server event; conflicting copies and
  /// integer/string wire-id collisions remain ambiguous and cannot be sent.
  static Set<Object> uniqueDeliveryIds(
    Iterable<Map<String, dynamic>> entries, {
    bool legacyReviews = false,
  }) {
    final byKey = <Object, Map<String, dynamic>>{};
    final ids = <Object, Object>{};
    final ambiguous = <Object>{};
    Object key(Object id) => id is int ? id.toString() : id;
    for (final entry in entries) {
      final id = _deliveryId(entry, legacyReviews);
      if (id == null) continue;
      final wireKey = key(id);
      final previous = byKey[wireKey];
      if (previous == null) {
        byKey[wireKey] = entry;
        ids[wireKey] = id;
      } else if (ids[wireKey] != id ||
          !_sameAcknowledgedPayload(previous, entry)) {
        ambiguous.add(wireKey);
      }
    }
    return {
      for (final entry in ids.entries)
        if (!ambiguous.contains(entry.key)) entry.value,
    };
  }

  static bool _hasStableDeliveryId(Object? id) =>
      id is int || (id is String && id.isNotEmpty);

  static bool _sameAcknowledgedPayload(
    Map<String, dynamic> current,
    Map<String, dynamic> acknowledged,
  ) {
    final immutableCurrent = {...current}..remove('delivery_attempted');
    final immutableAcknowledged = {...acknowledged}
      ..remove('delivery_attempted');
    return _sameJsonValue(immutableCurrent, immutableAcknowledged);
  }

  static bool _sameJsonValue(Object? left, Object? right) {
    if (left is Map && right is Map) {
      return left.length == right.length &&
          left.keys.every(
            (key) =>
                right.containsKey(key) && _sameJsonValue(left[key], right[key]),
          );
    }
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (var index = 0; index < left.length; index++) {
        if (!_sameJsonValue(left[index], right[index])) return false;
      }
      return true;
    }
    return left == right;
  }

  /// Drop the first [count] entries — the prefix a flush just delivered —
  /// and return how many remain. Entries enqueued while the flush ran are
  /// appended after that prefix, so they survive untouched.
  Future<int> removeFirst(int count, {String? ownerScope}) {
    final key = _storageKey(_outboxKey, ownerScope: ownerScope);
    final countsKey = _storageKey(_deckCountsKey, ownerScope: ownerScope);
    if (count <= 0) {
      return _withOutboxLock(() async {
        final prefs = await _prefsFor([key]);
        return _readOutbox(prefs, key).length;
      });
    }
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readOutbox(prefs, key);
      final remaining = list.length <= count
          ? <Map<String, dynamic>>[]
          : list.sublist(count);
      await _settleDeckCounts(list.take(count), key: countsKey);
      await _writeList(prefs, key, remaining);
      _dropDrainedIds(key, list.take(count));
      return remaining.length;
    });
  }

  /// A refresh may have omitted the marked card. While the mark is still
  /// durable it covers the restored copy, even if the app exits here.
  Future<void> prepareHiddenUndo(SavedQueue restored, {String? ownerScope}) {
    final key = _storageKey(_snapshotKey, ownerScope: ownerScope);
    return _withOutboxLock(() => _prepareUndo(key, restored));
  }

  Future<String?> _prepareUndo(
    String key,
    SavedQueue restored, {
    bool rating = false,
  }) async {
    // Retry transient read errors before committing either kind of Undo.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final saved = await _writeSnapshot(key, restored, allowPatch: rating);
        if (saved.written) return saved.prior;
      } catch (_) {
        // Never lose both the card and the action that covered it.
      }
    }
    throw LocalOutboxWriteException(key);
  }

  /// Remove only a positively never-attempted queued review. Legacy entries
  /// without this marker are uncertain and remain deliverable. Returns the
  /// removal result and pending count; never drops an ambiguous server commit.
  /// If any copy of the identity may have been sent, none can be undone.
  ///
  /// [restored] is the saved study queue as it was before that review. It is
  /// written first: until the review itself is gone it still covers the card,
  /// so a process that dies in between starts with one or the other, never
  /// with neither.
  ///
  /// Any throw means the review still counts as queued and may be tried again.
  Future<({bool removed, int remaining})> removeEntry(
    Object clientId, {
    String? ownerScope,
    SavedQueue? restored,
  }) {
    final key = _storageKey(_outboxKey, ownerScope: ownerScope);
    final snapshotKey = _storageKey(_snapshotKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readOutbox(prefs, key);
      if (list.any(
        (e) => e['client_id'] == clientId && e['delivery_attempted'] != false,
      )) {
        return (removed: false, remaining: list.length);
      }
      final at = list.indexWhere((e) => e['client_id'] == clientId);
      if (at < 0) return (removed: false, remaining: list.length);
      if (!uniqueDeliveryIds(list, legacyReviews: true).contains(clientId)) {
        throw LocalOutboxWriteException(key);
      }
      final entry = list[at];
      list.removeWhere((e) => e['client_id'] == clientId);
      String? prior;
      if (restored != null) {
        try {
          prior = await _prepareUndo(snapshotKey, restored, rating: true);
        } on LocalOutboxWriteException {
          // A failed earlier cache write can leave several originals on disk.
          // Check the one being withdrawn. Other pending cards retain their
          // own durable events and are overlaid independently on restart.
          final raw = await _readSnapshot(snapshotKey);
          final id = entry['card_id'];
          final original = restored.queue.where((c) => c.id == id);
          if (raw == null ||
              original.length != 1 ||
              original.single.guid != entry['guid'] ||
              list.any((e) => e['card_id'] == id)) {
            rethrow;
          }
          final durable = _cards(jsonDecode(raw)).where((c) => c.id == id);
          if (durable.length != 1 ||
              !_sameJsonValue(
                durable.single.toJson(),
                original.single.toJson(),
              )) {
            rethrow;
          }
        }
      }
      try {
        await _writeList(prefs, key, list);
      } catch (_) {
        // A thrown write proves nothing. Look at what is really stored.
        final bool stands;
        try {
          stands = _readList(
            await _prefsFor([key]),
            key,
          ).any((e) => e['client_id'] == clientId);
        } catch (_) {
          _dropUnsureRemoval(key, clientId);
          _unsureRemovals.putIfAbsent(key, () => []).add((
            at: at,
            entry: entry,
          ));
          throw LocalOutboxWriteException(key);
        }
        if (stands) {
          if (prior != null) {
            try {
              await _putSnapshot(snapshotKey, prior);
            } catch (_) {
              // The queued review still covers the card it belongs to.
            }
          }
          throw LocalOutboxWriteException(key);
        }
      }
      _dropPendingId(key, clientId);
      _dropUnsureRemoval(key, clientId);
      return (removed: true, remaining: list.length);
    });
  }

  void _dropUnsureRemoval(String key, Object clientId) {
    final unsure = _unsureRemovals[key];
    unsure?.removeWhere((e) => e.entry['client_id'] == clientId);
    if (unsure?.isEmpty ?? false) _unsureRemovals.remove(key);
  }

  /// Settle a review append that threw with unknown commit status against
  /// native truth, read in the outbox lock. Returns the pending count when
  /// native storage holds the review, which also lifts its quarantine; null
  /// when it is absent. Absent is not saved (contract B): its quarantined copy
  /// is dropped and tombstoned like a refusal, so the redo can be saved. A
  /// failed read throws and proves nothing.
  Future<int?> settleUnknownReview(Object clientId, {String? ownerScope}) =>
      _settleUnknown(_storageKey(_outboxKey, ownerScope: ownerScope), clientId);

  /// The flag counterpart of [settleUnknownReview].
  Future<int?> settleUnknownFlag(Object clientId, {String? ownerScope}) =>
      _settleUnknown(
        _storageKey(_flagOutboxKey, ownerScope: ownerScope),
        clientId,
      );

  /// A withdrawal reuses the insert's identity, so that identity alone cannot
  /// prove the replacement committed. Verify its complete payload, including
  /// every like identity to dismiss, without tombstoning the original insert.
  Future<int?> settleUnknownFlagWithdrawal(
    Map<String, dynamic> entry, {
    String? ownerScope,
  }) {
    final key = _storageKey(_flagOutboxKey, ownerScope: ownerScope);
    final expected = Map<String, dynamic>.from(entry);
    return _withOutboxLock(() async {
      final durable = _readList(await _prefsFor([key]), key);
      if (durable.any((e) => _sameAcknowledgedPayload(e, expected))) {
        return _pendingCount(key, durable);
      }
      // The replacement is proven absent. Its eager shared-cache copy must
      // not be persisted by an ACK merge for the still-durable original.
      _refusedFlagWithdrawals.putIfAbsent(key, () => []).add(expected);
      return null;
    });
  }

  Future<int?> _settleUnknown(String key, Object clientId) {
    return _withOutboxLock(() async {
      final durable = _readList(await _prefsFor([key]), key);
      _settleVisiblePending(key, durable);
      if (durable.any((e) => e['client_id'] == clientId)) {
        return _pendingCount(key, durable);
      }
      // The caller reports this action as not saved. Its copy must neither
      // block the redo nor ever persist or sync beside it.
      _dropPendingId(key, clientId);
      _tombstoneRefused(key, clientId);
      return null;
    });
  }

  /// Read the local-only catch-up choice and today's progress. Corrupt or old
  /// presentation state is disposable, so it falls back to opt-out rather
  /// than affecting the review outbox or queue load.
  Future<CatchUpLocalState> loadCatchUpState() {
    final key = _storageKey(catchUpKey);
    return _readCatchUpState(key);
  }

  /// Read the account captured by a delayed Undo, even after an owner change.
  Future<CatchUpLocalState> loadCatchUpStateForOwner(String? ownerScope) {
    final key = _storageKey(catchUpKey, ownerScope: ownerScope);
    return _readCatchUpState(key);
  }

  Future<CatchUpLocalState> _readCatchUpState(String key) {
    return _withOutboxLock(() async {
      // A settled writer may have refused its eager cache update. Read native
      // progress without replacing unrelated pending producer values in cache.
      final prefs = await _prefsFor([key]);
      final raw = prefs.getString(key);
      if (raw == null) return CatchUpLocalState.none;
      try {
        return CatchUpLocalState.fromJson(jsonDecode(raw));
      } catch (_) {
        return CatchUpLocalState.none;
      }
    });
  }

  Future<void> saveCatchUpState(
    CatchUpLocalState state, {
    String? ownerScope,
    bool Function()? canWrite,
  }) {
    final key = _storageKey(catchUpKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      // A blind progress write needs no native snapshot. Reading one first let
      // a failed optional read drop progress for a rating that already committed.
      final prefs = LocalReviewPreferences.writeOnly(await _writerPrefs);
      if (canWrite != null && !canWrite()) return;
      final written = await prefs.setString(key, jsonEncode(state.toJson()));
      if (!written) throw LocalOutboxWriteException(key);
    });
  }

  // --- Flag outbox ---
  //
  // A bad-card report queued mid-review. Mirrors the review outbox exactly
  // (append-only, oldest-first drain, shared lock) but is a wholly separate
  // list so its flush is isolated from the review flush.

  /// Append one flag; returns the new pending flag count. A withdrawal replaces
  /// its queued hide in one write, so a refused write or process exit cannot
  /// leave neither operation recorded. Capture the owner before any await.
  Future<int> enqueueFlag(Map<String, dynamic> entry) {
    final key = _storageKey(_flagOutboxKey);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readList(prefs, key);
      if (entry['op'] == 'dismiss') {
        list
          ..removeWhere((e) => e['client_id'] == entry['client_id'])
          ..add(Map<String, dynamic>.from(entry));
        // A previous refusal proves nothing about this retry's outcome.
        _refusedFlagWithdrawals[key]?.removeWhere(
          (refused) => _sameAcknowledgedPayload(entry, refused),
        );
        try {
          await _writeList(prefs, key, list);
        } catch (error) {
          if (error is LocalOutboxWriteException ||
              error is LocalPreferenceWriteNotCommitted) {
            // The eager cache contains the refused replacement. Reloading it
            // could erase another producer's pending writes; retain the exact
            // refusal so an ACK can ignore it without losing deletion authority
            // for the original hide. Unknown commits remain protected.
            _refusedFlagWithdrawals
                .putIfAbsent(key, () => [])
                .add(Map<String, dynamic>.from(entry));
          }
          rethrow;
        }
        _refusedFlagWithdrawals.remove(key);
        _dropPendingId(key, entry['client_id'] as Object);
        return list.length;
      }
      return _appendProducer(prefs, key, list, entry);
    });
  }

  /// Read the queued flags (serialized through the shared outbox lock).
  Future<List<Map<String, dynamic>>> flagOutbox({String? ownerScope}) {
    final key = _storageKey(_flagOutboxKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      return _readList(prefs, key);
    });
  }

  /// Drop the queued flag whose `client_id` matches — an undone one-tap flag
  /// that has not synced yet. Returns false when a flush already delivered it.
  Future<bool> removeFlagEntry(Object clientId) {
    final key = _storageKey(_flagOutboxKey);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readList(prefs, key);
      final before = list.length;
      list.removeWhere((e) => e['client_id'] == clientId);
      if (list.length != before) {
        await _writeList(prefs, key, list);
        _dropPendingId(key, clientId);
        return true;
      }
      return false;
    });
  }

  /// Drop the first [count] flags — the prefix a flag flush just delivered —
  /// and return how many remain. Flags enqueued while the flush ran are
  /// appended after that prefix, so they survive untouched.
  Future<int> removeFirstFlag(int count, {String? ownerScope}) {
    final key = _storageKey(_flagOutboxKey, ownerScope: ownerScope);
    if (count <= 0) {
      return _withOutboxLock(() async {
        final prefs = await _prefsFor([key]);
        return _readList(prefs, key).length;
      });
    }
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final list = _readList(prefs, key);
      final remaining = list.length <= count
          ? <Map<String, dynamic>>[]
          : list.sublist(count);
      await _writeList(prefs, key, remaining);
      _dropDrainedIds(key, list.take(count));
      return remaining.length;
    });
  }

  // --- Like preferences ---

  /// Disposable, owner-scoped cache of open likes and their withdrawal IDs.
  Future<List<Map<String, dynamic>>> likedFlags({String? ownerScope}) {
    final key = _storageKey(_likedFlagsKey, ownerScope: ownerScope);
    return _withOutboxLock(() async => _readList(await _prefsFor([key]), key));
  }

  Future<void> replaceLikedFlags(
    List<Map<String, dynamic>> flags, {
    String? ownerScope,
    bool Function()? canWrite,
  }) {
    final key = _storageKey(_likedFlagsKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      if (canWrite != null && !canWrite()) return;
      await _writeList(prefs, key, flags);
    });
  }

  // --- Hidden cards ---
  //
  // Cards German flagged as "don't like" or "delete" stay out of the queue
  // until the weekly review resolves the flag. The server's open flags are the
  // truth; this local set only covers the gap before a flag syncs and offline
  // cold starts, and is replaced wholesale whenever the server set is known.

  static const hideReasons = {'dislike', 'delete'};
  static const dismissOp = 'dismiss';

  /// Apply queued hides and withdrawals, oldest first, on top of [base].
  static Set<HiddenFlag> applyPendingFlagOps(
    Set<HiddenFlag> base,
    Iterable<Map<String, dynamic>> pending,
  ) {
    final next = {...base};
    for (final entry in pending) {
      final id = entry['card_id'];
      if (id is! num) continue;
      final clientId = entry['client_id'];
      if (entry['op'] == dismissOp && entry['reason'] != 'like') {
        if (clientId is String) {
          next.remove((cardId: id.toInt(), clientId: clientId));
        }
      } else if (hideReasons.contains(entry['reason'])) {
        next.add((
          cardId: id.toInt(),
          clientId: clientId is String ? clientId : null,
        ));
      }
    }
    return next;
  }

  Future<Set<int>> hiddenCardIds() async => {
    for (final flag in await hiddenFlags()) flag.cardId,
  };

  /// Read both pieces together. An ACK between separate reads could
  /// otherwise leave a stale cache paired with an already-drained outbox.
  Future<Set<HiddenFlag>> hiddenFlags() {
    final key = _storageKey(_hiddenCardsKey);
    final pending = _storageKey(_flagOutboxKey);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key, pending]);
      final cached = _readHidden(prefs, key);
      try {
        return applyPendingFlagOps(cached, _readList(prefs, pending));
      } on LocalOutboxCorruptException {
        // Preserve the unreadable outbox for recovery.
        return cached;
      }
    });
  }

  Future<void> addHiddenCard(int cardId, {String? clientId}) => _updateHidden(
    (flags) => flags..add((cardId: cardId, clientId: clientId)),
  );

  Future<void> removeHiddenFlag(HiddenFlag flag, {String? ownerScope}) =>
      _updateHidden((flags) => flags..remove(flag), ownerScope: ownerScope);

  /// Bind a delayed refresh to its namespace and recheck cancellation in-lock.
  Future<void> replaceHiddenCards(
    Set<int> cardIds, {
    String? ownerScope,
    bool Function()? canWrite,
  }) => replaceHiddenFlags(
    {for (final cardId in cardIds) (cardId: cardId, clientId: null)},
    ownerScope: ownerScope,
    canWrite: canWrite,
  );

  Future<void> replaceHiddenFlags(
    Set<HiddenFlag> flags, {
    String? ownerScope,
    bool Function()? canWrite,
  }) => _updateHidden(
    (_) => {...flags},
    ownerScope: ownerScope,
    canWrite: canWrite,
  );

  Future<void> _updateHidden(
    Set<HiddenFlag> Function(Set<HiddenFlag>) change, {
    String? ownerScope,
    bool Function()? canWrite,
  }) {
    final key = _storageKey(_hiddenCardsKey, ownerScope: ownerScope);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      if (canWrite != null && !canWrite()) return;
      final next = change(_readHidden(prefs, key));
      await _writeHidden(prefs, key, next);
    });
  }

  Future<void> _writeHidden(
    LocalReviewPreferences prefs,
    String key,
    Set<HiddenFlag> next,
  ) async {
    final written = await prefs.setString(
      key,
      jsonEncode([
        for (final flag in next)
          if (flag.clientId case final String clientId)
            {'card_id': flag.cardId, 'client_id': clientId}
          else
            flag.cardId,
      ]),
    );
    if (!written) throw LocalOutboxWriteException(key);
  }

  Set<HiddenFlag> _readHidden(LocalReviewPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null) return {};
    try {
      return {
        for (final entry in jsonDecode(raw) as List)
          if (entry is num)
            (cardId: entry.toInt(), clientId: null)
          else if (entry case {
            'card_id': final int id,
            'client_id': final String clientId,
          })
            (cardId: id, clientId: clientId),
      };
    } catch (_) {
      return {};
    }
  }

  /// Read the local, disposable primer-remediation queue for [now]'s local
  /// calendar day. Entries from an earlier day expire when the app next opens;
  /// the queue is a same-day nudge, not durable user history.
  Future<List<LocalRemediationItem>> remediationQueue({DateTime? now}) {
    final key = _storageKey(remediationKey);
    final today = _dayKey(now ?? DateTime.now());
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final current = _readRemediations(prefs, key)
          .where((item) => item.dayKey == today)
          .take(maxDailyRemediations)
          .toList();
      final all = _readRemediations(prefs, key);
      if (current.length != all.length) {
        await _writeList(prefs, key, [
          for (final item in current) item.toJson(),
        ]);
      }
      return current;
    });
  }

  /// Add unique same-day concept ids, keeping the oldest three. This is a
  /// local cache only: nothing here is sent to Supabase or the review outbox.
  Future<List<LocalRemediationItem>> enqueueRemediation(
    Iterable<String> nodeIds, {
    DateTime? now,
    String? ownerScope,
    bool Function()? canWrite,
  }) {
    final key = _storageKey(remediationKey, ownerScope: ownerScope);
    final queuedAt = now ?? DateTime.now();
    final today = _dayKey(queuedAt);
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final current = _readRemediations(prefs, key)
          .where((item) => item.dayKey == today)
          .take(maxDailyRemediations)
          .toList();
      if (canWrite != null && !canWrite()) return current;
      final seen = {for (final item in current) item.nodeId};
      for (final nodeId in nodeIds) {
        final normalized = nodeId.trim();
        if (normalized.isEmpty || normalized == 'none') continue;
        if (current.length >= maxDailyRemediations) break;
        if (seen.add(normalized)) {
          current.add(
            LocalRemediationItem(nodeId: normalized, queuedAt: queuedAt),
          );
        }
      }
      await _writeList(prefs, key, [for (final item in current) item.toJson()]);
      return current;
    });
  }

  final _completedRemediations = ValueNotifier<int>(0);
  ValueListenable<int> get completedRemediations => _completedRemediations;

  Future<void> primerOpened(String nodeId) async {
    try {
      if (await completeRemediation(nodeId)) _completedRemediations.value++;
    } catch (_) {
      debugPrint('Recall: remediation completion skipped (non-fatal)');
    }
  }

  /// Mark one primer remediation as read. Returns false when it was already
  /// gone, which makes repeated route completions harmless.
  Future<bool> completeRemediation(String nodeId, {DateTime? now}) {
    final key = _storageKey(remediationKey);
    final today = _dayKey(now ?? DateTime.now());
    return _withOutboxLock(() async {
      final prefs = await _prefsFor([key]);
      final current = _readRemediations(prefs, key)
          .where((item) => item.dayKey == today)
          .take(maxDailyRemediations)
          .toList();
      final before = current.length;
      current.removeWhere((item) => item.nodeId == nodeId);
      if (current.length == before) return false;
      await _writeList(prefs, key, [for (final item in current) item.toJson()]);
      return true;
    });
  }

  /// Drop the cached snapshot + outboxes (called on sign-out so the next user
  /// on a shared browser can't see the previous user's cards/reviews/flags).
  /// Sign-out opts into [requireEmptyOutboxes]: inspect both outboxes and clear
  /// in one lock acquisition, never using an earlier, possibly stale count.
  /// [ownerScope] pins all removals to the account that began the operation.
  Future<void> clear({
    String? ownerScope,
    bool requireEmptyOutboxes = false,
    bool Function()? canClear,
  }) {
    final snapshotKey = _storageKey(_snapshotKey, ownerScope: ownerScope);
    final outboxKey = _storageKey(_outboxKey, ownerScope: ownerScope);
    final flagOutboxKey = _storageKey(_flagOutboxKey, ownerScope: ownerScope);
    final catchUpStorageKey = _storageKey(catchUpKey, ownerScope: ownerScope);
    final remediationStorageKey = _storageKey(
      remediationKey,
      ownerScope: ownerScope,
    );
    final hiddenStorageKey = _storageKey(
      _hiddenCardsKey,
      ownerScope: ownerScope,
    );
    return _withOutboxLock(() async {
      final prefs = await _allPrefs;
      if (requireEmptyOutboxes) {
        final pendingReviews = _pendingCount(
          outboxKey,
          _readOutbox(prefs, outboxKey),
        );
        final pendingFlags = _pendingCount(
          flagOutboxKey,
          _readList(prefs, flagOutboxKey),
        );
        if (pendingReviews + pendingFlags > 0) {
          throw LocalOutboxNotEmptyException(
            pendingReviews: pendingReviews,
            pendingFlags: pendingFlags,
          );
        }
      }
      if (canClear != null && !canClear()) {
        throw StateError('Recall account changed while signing out.');
      }
      for (final key in prefs.getKeys()) {
        if (key == snapshotKey ||
            key == _recoveryKey(snapshotKey) ||
            key == _undoKey(snapshotKey) ||
            key == '$snapshotKey:current' ||
            key.startsWith('$snapshotKey:deck:')) {
          await prefs.remove(key);
        }
      }
      _acknowledgedSnapshot = null;
      _acknowledgedCardIds = null;
      await _removeOutboxForClear(prefs, outboxKey);
      await _removeOutboxForClear(prefs, flagOutboxKey);
      await prefs.remove(catchUpStorageKey);
      await prefs.remove(remediationStorageKey);
      await prefs.remove(hiddenStorageKey);
      await prefs.remove(_storageKey(_likedFlagsKey, ownerScope: ownerScope));
      await prefs.remove(_storageKey(_deckCountsKey, ownerScope: ownerScope));
      await prefs.remove(_storageKey(_dailyReviewsKey, ownerScope: ownerScope));
    });
  }

  Future<void> _removeOutboxForClear(
    LocalReviewPreferences prefs,
    String key,
  ) async {
    // An unacknowledged clear keeps every unknown append quarantined.
    if (!await prefs.remove(key)) throw LocalOutboxWriteException(key);
    _uncertainAppends.remove(key);
    _unsureRemovals.remove(key);
    _refusedIds.remove(key);
    _refusedFlagWithdrawals.remove(key);
  }

  Future<int> _appendProducer(
    LocalReviewPreferences prefs,
    String key,
    List<Map<String, dynamic>> durable,
    Map<String, dynamic> entry,
  ) async {
    _settleVisiblePending(key, durable);
    final incomingId = entry['client_id'];
    // A retry under a still-unknown action's own id replaces its quarantined
    // copy: one delivery identity can never apply twice. Durable copies are
    // returned unchanged below.
    if (incomingId != null) _dropPendingId(key, incomingId);
    if (_uncertainAppends[key]?.isNotEmpty ?? false) {
      // An absent action from a thrown native call might already have been
      // delivered and drained elsewhere. Retrying it would double-apply it.
      throw LocalOutboxWriteException(key);
    }

    if (incomingId != null &&
        durable.any((item) => item['client_id'] == incomingId)) {
      // A caller retrying a previously committed action must not duplicate it
      // or replace a durable delivery_attempted marker.
      return durable.length;
    }
    final appended = Map<String, dynamic>.from(entry);
    durable.add(appended);
    final encoded = jsonEncode(durable);
    bool written;
    try {
      written = await prefs.setString(key, encoded);
    } catch (error, stackTrace) {
      if (error is LocalPreferenceWriteNotCommitted) {
        // The incoming action was rejected, so the controller stays on this
        // card. Retaining it would replay it alongside a fresh-ID retry click.
        // Earlier unknown actions keep their original status.
        _tombstoneRefused(key, incomingId);
        rethrow;
      }
      _uncertainAppends.putIfAbsent(key, () => []).add(appended);
      try {
        _settleVisiblePending(key, _readList(await _prefsFor([key]), key));
      } catch (_) {
        // A failed reconciliation read cannot grant retry authority.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (!written) {
      // A definite refusal is dropped like a quota refusal: the next write
      // never persists it beside the caller's fresh-ID redo.
      _tombstoneRefused(key, incomingId);
      throw LocalOutboxWriteException(key);
    }
    _settleVisiblePending(key, durable);
    _settleUnsureRemovals(key, durable);
    return durable.length;
  }

  void _settleVisiblePending(String key, List<Map<String, dynamic>> durable) {
    final ids = {
      for (final item in durable)
        if (item['client_id'] != null) item['client_id'],
    };
    final entries = _uncertainAppends[key];
    entries?.removeWhere(
      (e) => e['client_id'] != null && ids.contains(e['client_id']),
    );
    if (entries?.isEmpty ?? false) _uncertainAppends.remove(key);
    // A refused id that later appears durable actually committed (or was
    // re-minted and accepted): it must rejoin acknowledgement merges.
    final refused = _refusedIds[key];
    refused?.removeWhere(ids.contains);
    if (refused?.isEmpty ?? false) _refusedIds.remove(key);
  }

  void _tombstoneRefused(String key, Object? id) {
    if (id != null) _refusedIds.putIfAbsent(key, () => {}).add(id);
  }

  int _pendingCount(String key, List<Map<String, dynamic>> durable) {
    final ids = <Object?>{
      for (final item in durable)
        if (item['client_id'] != null) item['client_id'],
    };
    var count = durable.length;
    for (final item in _uncertainAppends[key] ?? const []) {
      final id = item['client_id'];
      if (id == null || ids.add(id)) count++;
    }
    return count;
  }

  void _dropPendingId(String key, Object id) {
    final entries = _uncertainAppends[key];
    entries?.removeWhere((e) => e['client_id'] == id);
    if (entries?.isEmpty ?? false) _uncertainAppends.remove(key);
  }

  void _dropDrainedIds(String key, Iterable<Map<String, dynamic>> drained) {
    for (final item in drained) {
      final id = item['client_id'];
      if (id != null) _dropPendingId(key, id);
    }
  }

  List<Map<String, dynamic>> _readOutbox(
    LocalReviewPreferences prefs,
    String key,
  ) {
    final list = _readList(prefs, key);
    _settleUnsureRemovals(key, list);
    for (final (:at, :entry) in [...?_unsureRemovals[key]]) {
      list.insert(min(at, list.length), {...entry});
    }
    return list;
  }

  /// A review that [durable] storage holds was not removed after all.
  void _settleUnsureRemovals(String key, List<Map<String, dynamic>> durable) {
    for (final (at: _, :entry) in [...?_unsureRemovals[key]]) {
      final id = entry['client_id'] as Object;
      if (durable.any((e) => e['client_id'] == id)) _dropUnsureRemoval(key, id);
    }
  }

  List<Map<String, dynamic>> _readList(
    LocalReviewPreferences prefs,
    String key,
  ) => _decodeList(prefs.getString(key), key);

  List<Map<String, dynamic>> _decodeList(String? raw, String key) {
    if (raw == null) return [];
    try {
      return [
        for (final e in (jsonDecode(raw) as List))
          Map<String, dynamic>.from(e as Map),
      ];
    } catch (error) {
      // A malformed durable outbox is not the same as an empty one. Failing
      // closed keeps sign-out and sync from silently deleting study actions
      // that need recovery.
      throw LocalOutboxCorruptException(key, error);
    }
  }

  List<LocalRemediationItem> _readRemediations(
    LocalReviewPreferences prefs,
    String key,
  ) => [
    for (final entry in _readList(prefs, key))
      if (entry['node_id'] is String && entry['queued_at'] is String)
        LocalRemediationItem.fromJson(entry),
  ];

  Future<void> _writeList(
    LocalReviewPreferences prefs,
    String key,
    List<Map<String, dynamic>> list,
  ) async {
    final written = await prefs.setString(key, jsonEncode(list));
    if (!written) {
      throw LocalOutboxWriteException(key);
    }
    _settleUnsureRemovals(key, list);
  }
}

/// One same-day local primer-remediation item. It has no server identity and
/// is intentionally disposable; removing it is the completion state.
class LocalRemediationItem {
  final String nodeId;
  final DateTime queuedAt;

  const LocalRemediationItem({required this.nodeId, required this.queuedAt});

  String get dayKey => _dayKey(queuedAt);

  factory LocalRemediationItem.fromJson(Map<String, dynamic> json) =>
      LocalRemediationItem(
        nodeId: json['node_id'] as String,
        queuedAt: DateTime.parse(json['queued_at'] as String),
      );

  Map<String, dynamic> toJson() => {
    'node_id': nodeId,
    'queued_at': queuedAt.toUtc().toIso8601String(),
  };
}

String _dayKey(DateTime value) {
  final local = value.toLocal();
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  return '${local.year}-$month-$day';
}

class LocalOutboxCorruptException implements Exception {
  final String key;
  final Object cause;
  const LocalOutboxCorruptException(this.key, this.cause);

  @override
  String toString() =>
      'Recall could not read the pending study actions ($key).';
}

class LocalOutboxWriteException implements Exception {
  final String key;
  const LocalOutboxWriteException(this.key);

  @override
  String toString() => 'Recall could not save the pending study action ($key).';
}

class LocalOutboxNotEmptyException implements Exception {
  final int pendingReviews;
  final int pendingFlags;

  const LocalOutboxNotEmptyException({
    required this.pendingReviews,
    required this.pendingFlags,
  });
}
