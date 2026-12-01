import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../review/data/recall_api.dart';
import '../domain/recall_prefs.dart';
import '../domain/recall_prefs_patch.dart';

/// Owns Recall's account-scoped study preferences ([RecallPrefs]).
///
/// Local hydration is deliberately separate from [syncOwner]: the signed-in
/// queue can use the owner's last known settings immediately, while replaying a
/// pending write and refreshing from Supabase happen off the startup path.
/// Every offline update keeps one durable pending record of the fields this
/// device changed ([RecallPrefsPatch]). Replay reads the cloud row and merges
/// only those fields into it, so another device's change to a different field
/// survives, and an edit older than the one already stored for the same field
/// does not win. The record stays until the server accepts it.
class RecallPrefsController extends ChangeNotifier {
  /// Legacy single-account mirror. It has no owner marker, so product startup
  /// discards it instead of ever assigning it to an authenticated account.
  static const localKey = 'recall_prefs_v1';
  static const _ownerLocalPrefix = 'recall_prefs_v2';
  static const _ownerPendingPrefix = 'recall_prefs_pending_v1';
  static const _ownerCorruptPendingPrefix = 'recall_prefs_pending_corrupt_v1';

  final RecallApi api;
  final Future<SharedPreferences> Function() _prefsLoader;
  final DateTime Function() _clock;

  RecallPrefsController({
    required this.api,
    Future<SharedPreferences> Function()? prefsLoader,
    DateTime Function()? clock,
  }) : _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
       _clock = clock ?? DateTime.now;

  RecallPrefs _value = const RecallPrefs();
  bool _hasStored = false;
  String? _ownerId;
  bool _ownerReady = false;
  bool _applyingCloudUpdate = false;
  bool _cacheNeedsReload = false;
  int _version = 0;
  // Optimistic UI state alone cannot prove that an update reached storage.
  // A retry of the same value must persist it again after a local failure.
  int? _durableVersion;
  // Edits shown locally whose pending record has not been stored yet (a local
  // write failed). The next update stores them together with its own edit.
  RecallPrefsPatch? _unsavedEdit;
  Future<void> _localTail = Future<void>.value();
  Future<void> _syncTail = Future<void>.value();
  Future<void>? _queuedSync;

  RecallPrefs get value => _value;
  bool get hasStoredPrefs => _hasStored;
  String? get activeOwnerId => _ownerId;

  bool isActiveOwner(String ownerId) => _ownerReady && _ownerId == ownerId;

  /// True only while listeners receive a cloud refresh. Local settings edits
  /// still apply immediately; an unsolicited device update may defer queue
  /// reshaping until the current study card has been completed.
  bool get applyingCloudUpdate => _applyingCloudUpdate;

  static String localKeyForOwner(String ownerId) =>
      '$_ownerLocalPrefix:${_ownerKey(ownerId)}';

  static String pendingKeyForOwner(String ownerId) =>
      '$_ownerPendingPrefix:${_ownerKey(ownerId)}';

  @visibleForTesting
  static String corruptPendingKeyForOwner(String ownerId) =>
      '$_ownerCorruptPendingPrefix:${_ownerKey(ownerId)}';

  static String _ownerKey(String ownerId) =>
      sha256.convert(utf8.encode(ownerId)).toString();

  /// Backwards-compatible full hydration for non-product callers and older
  /// tests. Product startup uses [activateOwner] plus an unawaited [syncOwner]
  /// so cloud latency never gates first paint or the offline queue.
  Future<void> load() async {
    final ownerId = api.currentUser?.id;
    if (ownerId == null) {
      await _loadLegacyCompatibility();
      await _syncLegacyCompatibility();
      return;
    }
    await activateOwner(ownerId);
    await syncOwner();
  }

  /// Selects [ownerId] and hydrates only that owner's on-device state.
  Future<void> activateOwner(String ownerId) {
    if (ownerId.isEmpty) {
      throw ArgumentError.value(ownerId, 'ownerId', 'must not be empty');
    }
    return _withLocalLock(() async {
      if (_ownerId == ownerId && _ownerReady) return;

      _ownerId = ownerId;
      _ownerReady = false;
      _version++;
      _resetValue();

      final prefs = await _prefsLoader();
      await _ensureCacheReloaded(prefs);
      final ownerKey = localKeyForOwner(ownerId);
      final localRaw = prefs.get(ownerKey);

      // The old mirror has no owner marker. Even a restored session cannot
      // prove which account wrote it, so discard it and let the owner-scoped
      // mirror or Supabase source of truth restore the current account.
      if (prefs.containsKey(localKey)) {
        await _removeStrict(prefs, localKey);
      }

      final pendingRaw = prefs.get(pendingKeyForOwner(ownerId));
      final pending = _decodePending(pendingRaw);
      final local = _decode(localRaw);
      final selected = pending?.value ?? local;
      if (selected != null) {
        _value = selected;
        _hasStored = true;
      }
      _durableVersion = _version;
      _ownerReady = true;
      notifyListeners();
    });
  }

  /// Clears account-specific values from memory without deleting that owner's
  /// mirror or pending write. Returning to the account restores both.
  Future<void> releaseOwner() => _withLocalLock(() async {
    _ownerId = null;
    _ownerReady = false;
    _version++;
    _resetValue();
    try {
      final prefs = await _prefsLoader();
      await _removeStrict(prefs, localKey);
    } finally {
      notifyListeners();
    }
  });

  /// Replays the current owner's latest pending value before considering cloud
  /// state. Never throws: this is a reconnect/startup optimization and the
  /// durable local pending record is the recovery contract.
  Future<void> syncOwner() {
    // Keep one follow-up behind the active request. A stalled cloud request
    // must not accumulate a new queued fetch on every reconnect/timer tick.
    final queued = _queuedSync;
    if (queued != null) return queued;
    final run = _syncTail.then((_) {
      _queuedSync = null;
      return _syncOwnerOnce();
    });
    _queuedSync = run;
    _syncTail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _syncOwnerOnce() async {
    final ownerId = _ownerId;
    if (ownerId == null || !_ownerReady) return;
    if (api.currentUser?.id != ownerId) return;

    try {
      final prefs = await _prefsLoader();
      await _withLocalLock(() => _ensureCacheReloaded(prefs));
      final pendingKey = pendingKeyForOwner(ownerId);
      final pendingRaw = prefs.get(pendingKey);
      if (pendingRaw != null) {
        final pending = _decodePending(pendingRaw);
        if (pending == null) {
          // A malformed pending record cannot be replayed, but leaving it
          // in the authoritative pending slot would block every later cloud
          // refresh. Preserve the raw recovery evidence under the same hashed
          // owner scope, then clear only the unchanged corrupt value.
          await _withLocalLock(() async {
            if (prefs.get(pendingKey) != pendingRaw) return;
            await _setStringStrict(
              prefs,
              corruptPendingKeyForOwner(ownerId),
              pendingRaw is String ? pendingRaw : jsonEncode(pendingRaw),
            );
            await _removeStrict(prefs, pendingKey);
          });
        } else {
          if (_ownerId != ownerId || api.currentUser?.id != ownerId) return;
          final versionAtSend = _version;
          final Map<String, dynamic> accepted;
          try {
            if (pending.legacy) {
              // An older build queued the whole object and cannot say which
              // fields changed; replay it as it always was.
              accepted = pending.value.toJson();
            } else {
              // Merge only this device's edits into the row as it is now, so
              // fields another device changed meanwhile are kept.
              final cloud = await api.fetchRecallPrefs();
              if (_ownerId != ownerId || api.currentUser?.id != ownerId) {
                return;
              }
              // With no row yet, the first write carries the whole value, as
              // before, so no reader falls back to a default for a field.
              accepted = pending.patch.applyTo(
                cloud ?? pending.value.toJson(),
                now: _clock(),
              );
            }
            await api.saveRecallPrefs(accepted);
          } catch (_) {
            debugPrint('Recall: prefs cloud write deferred (offline?)');
            return;
          }

          // A newer update may have replaced the pending record while this
          // write was in flight. Clear only the edits the server accepted.
          await _withLocalLock(() async {
            final currentRaw = prefs.get(pendingKey);
            if (currentRaw != pendingRaw) {
              final current = _decodePending(currentRaw);
              if (current == null || current.legacy) return;
              final rest = current.patch.without(pending.patch);
              if (rest.isEmpty) {
                await _removeStrict(prefs, pendingKey);
              } else if (rest.values.length != current.patch.values.length) {
                await _setStringStrict(
                  prefs,
                  pendingKey,
                  _PendingPrefs(current.value, rest).encode(),
                );
              }
              return;
            }
            // The row now holds this device's edits plus every other field as
            // stored. Repair the mirror to it before removing the durable
            // pending record (the update may have persisted only that).
            final merged = RecallPrefs.fromJson(accepted);
            await _setStringStrict(
              prefs,
              localKeyForOwner(ownerId),
              jsonEncode(merged.toJson()),
            );
            await _removeStrict(prefs, pendingKey);
            if (_ownerId != ownerId ||
                !_ownerReady ||
                _version != versionAtSend ||
                merged == _value) {
              return;
            }
            _value = merged;
            _hasStored = true;
            _durableVersion = _version;
            _unsavedEdit = null;
            _applyingCloudUpdate = true;
            try {
              notifyListeners();
            } finally {
              _applyingCloudUpdate = false;
            }
          });
          // The row just written is current. Do not immediately replace it
          // with a lagging read replica or stale fake/cloud response.
          return;
        }
      }

      final versionAtFetch = _version;
      Map<String, dynamic>? cloud;
      try {
        if (_ownerId != ownerId || api.currentUser?.id != ownerId) return;
        cloud = await api.fetchRecallPrefs();
      } catch (_) {
        debugPrint('Recall: cloud prefs unavailable (non-fatal)');
        return;
      }
      if (cloud == null) return;
      final next = RecallPrefs.fromJson(cloud);
      await _withLocalLock(() async {
        if (_ownerId != ownerId ||
            !_ownerReady ||
            _version != versionAtFetch ||
            prefs.containsKey(pendingKey)) {
          return;
        }
        await _setStringStrict(
          prefs,
          localKeyForOwner(ownerId),
          jsonEncode(next.toJson()),
        );
        _value = next;
        _hasStored = true;
        _durableVersion = _version;
        // Cloud state replaces any edit whose local write was refused.
        _unsavedEdit = null;
        _applyingCloudUpdate = true;
        try {
          notifyListeners();
        } finally {
          _applyingCloudUpdate = false;
        }
      });
    } catch (_) {
      debugPrint('Recall: local prefs sync unavailable (non-fatal)');
    }
  }

  /// Applies a new value locally, adds the changed fields to the pending
  /// record, then makes one best-effort cloud replay.
  Future<void> update(RecallPrefs next) async {
    final ownerId = _ownerId;
    if (ownerId == null) {
      await _updateLegacyCompatibility(next);
      return;
    }
    if (next == _value && _hasStored && _durableVersion == _version) {
      await syncOwner();
      return;
    }

    final edit = (_unsavedEdit ?? RecallPrefsPatch.empty).followedBy(
      RecallPrefsPatch.between(_value, next, _clock()),
    );
    _unsavedEdit = edit;
    _value = next;
    _hasStored = true;
    _version++;
    final version = _version;
    notifyListeners();

    final encoded = jsonEncode(next.toJson());
    await _withLocalLock(() async {
      final prefs = await _prefsLoader();
      // Pending first: a crash between these writes still restores the user's
      // new value and can never let stale cloud state win.
      if (!edit.isEmpty) {
        final pendingKey = pendingKeyForOwner(ownerId);
        final existingRaw = prefs.get(pendingKey);
        final existing = _decodePending(existingRaw);
        if (existingRaw != null && (existing == null || existing.legacy)) {
          // An older build's whole object (or an unreadable record) cannot
          // say which fields it changed, including deck overrides it removed.
          // Keep replacing it whole, as that build did, so none of its edits
          // are lost; it replays whole once and later edits become patches.
          await _setStringStrict(prefs, pendingKey, encoded);
        } else {
          final queued = existing?.patch ?? RecallPrefsPatch.empty;
          await _setStringStrict(
            prefs,
            pendingKey,
            _PendingPrefs(next, queued.followedBy(edit)).encode(),
          );
        }
      }
      await _setStringStrict(prefs, localKeyForOwner(ownerId), encoded);
      if (_ownerId == ownerId && _version == version) {
        _durableVersion = version;
      }
      if (identical(_unsavedEdit, edit)) _unsavedEdit = null;
    });
    if (_ownerId == ownerId) await syncOwner();
  }

  RecallPrefs? _decode(Object? raw) {
    if (raw == null) return null;
    try {
      if (raw is! String) {
        throw const FormatException('Stored preferences must be JSON text.');
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('Stored preferences must be an object.');
      }
      return RecallPrefs.fromJson(decoded);
    } catch (_) {
      debugPrint('Recall: local prefs decode failed (non-fatal)');
      return null;
    }
  }

  /// The pending record in [raw]: the latest local value with this build's
  /// field patch, or an older build's whole settings object. Null when absent
  /// or unreadable.
  _PendingPrefs? _decodePending(Object? raw) {
    if (raw == null) return null;
    try {
      if (raw is! String) {
        throw const FormatException('Stored preferences must be JSON text.');
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('Stored preferences must be an object.');
      }
      final value = RecallPrefs.fromJson(decoded);
      final patch = decoded[_PendingPrefs.patchKey];
      if (patch == null) {
        return _PendingPrefs(
          value,
          RecallPrefsPatch.wholeValue(value),
          legacy: true,
        );
      }
      if (patch is! Map) {
        throw const FormatException('Pending settings patch is malformed.');
      }
      return _PendingPrefs(value, RecallPrefsPatch.fromJson(patch));
    } catch (_) {
      debugPrint('Recall: pending prefs decode failed (non-fatal)');
      return null;
    }
  }

  void _resetValue() {
    _value = const RecallPrefs();
    _hasStored = false;
    _durableVersion = null;
    _unsavedEdit = null;
  }

  Future<void> _withLocalLock(Future<void> Function() action) {
    final run = _localTail.then((_) => action());
    _localTail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _setStringStrict(
    SharedPreferences prefs,
    String key,
    String value,
  ) async {
    try {
      if (!await prefs.setString(key, value)) {
        throw StateError('Recall preferences could not be persisted.');
      }
    } catch (_) {
      await _reloadAfterFailure(prefs);
      rethrow;
    }
  }

  Future<void> _removeStrict(SharedPreferences prefs, String key) async {
    try {
      if (!await prefs.remove(key)) {
        throw StateError('Recall preferences could not be released.');
      }
    } catch (_) {
      await _reloadAfterFailure(prefs);
      rethrow;
    }
  }

  Future<void> _reloadAfterFailure(SharedPreferences prefs) async {
    // SharedPreferences changes its cache before the backend accepts a write
    // or removal. Never replay a refused value or forget a still-pending one.
    _cacheNeedsReload = true;
    try {
      await _ensureCacheReloaded(prefs);
    } catch (_) {
      // Preserve the original storage error.
    }
  }

  Future<void> _ensureCacheReloaded(SharedPreferences prefs) async {
    if (!_cacheNeedsReload) return;
    // If readback also failed, later sync/activation must retry it before
    // trusting this process's optimistic cache again.
    await prefs.reload();
    _cacheNeedsReload = false;
  }

  Future<void> _loadLegacyCompatibility() async {
    final prefs = await _prefsLoader();
    final local = _decode(prefs.get(localKey));
    if (local != null) {
      _value = local;
      _hasStored = true;
      notifyListeners();
    }
  }

  Future<void> _syncLegacyCompatibility() async {
    try {
      final cloud = await api.fetchRecallPrefs();
      if (cloud == null) return;
      _value = RecallPrefs.fromJson(cloud);
      _hasStored = true;
      final prefs = await _prefsLoader();
      await prefs.setString(localKey, jsonEncode(_value.toJson()));
      notifyListeners();
    } catch (_) {
      debugPrint('Recall: cloud prefs unavailable (non-fatal)');
    }
  }

  Future<void> _updateLegacyCompatibility(RecallPrefs next) async {
    if (next == _value && _hasStored) return;
    _value = next;
    _hasStored = true;
    notifyListeners();
    final prefs = await _prefsLoader();
    await prefs.setString(localKey, jsonEncode(next.toJson()));
    try {
      await api.saveRecallPrefs(next.toJson());
    } catch (_) {
      debugPrint('Recall: prefs cloud write deferred (offline?)');
    }
  }
}

/// One owner's pending settings record. It keeps the full latest local value
/// (what this device shows, and what an older build would replay after a
/// downgrade) next to the patch of fields this device changed, which is what
/// this build sends.
class _PendingPrefs {
  static const patchKey = 'pending_patch';

  final RecallPrefs value;
  final RecallPrefsPatch patch;

  /// An older build queued the whole object with no patch.
  final bool legacy;

  const _PendingPrefs(this.value, this.patch, {this.legacy = false});

  String encode() => jsonEncode({...value.toJson(), patchKey: patch.toJson()});
}
