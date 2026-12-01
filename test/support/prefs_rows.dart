import 'dart:convert';

import 'package:health_anki_flutter/features/settings/domain/recall_prefs_patch.dart';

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
