import 'dart:convert';

import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs_patch.dart';

/// Run the controller's merge against a fixture's in-memory read/write hooks.
/// The transport and interleaving tests use the real RecallApi implementation.
mixin FakeRecallPrefsMerge implements RecallApi {
  Future<void> writePrefsRow(Map<String, dynamic> value);

  @override
  Future<Map<String, dynamic>?> mergeRecallPrefs(
    String ownerId,
    RecallPrefsMerge merge,
  ) async {
    final next = merge(await fetchRecallPrefs(ownerId: ownerId));
    if (next != null) await writePrefsRow(next);
    return next;
  }
}

/// A saved `recall_prefs` row without its per-field edit times, which carry
/// the device clock and are checked by the patch tests.
Map<String, dynamic> withoutEditStamps(Map<String, dynamic> row) =>
    Map<String, dynamic>.of(row)..remove(RecallPrefsPatch.editedAtKey);

/// The full local value a pending settings record holds, without the patch of
/// changed fields that travels next to it.
Map<String, dynamic>? pendingValue(Object? raw) => raw == null
    ? null
    : (Map<String, dynamic>.from(jsonDecode(raw as String) as Map)
        ..remove('pending_patch'));
