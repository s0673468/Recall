import 'recall_prefs.dart';

/// The study-settings fields one device changed, with when it changed each.
///
/// Settings are one `recall_prefs` JSON row shared by every device (phone,
/// tablet, Recall Hub). Replaying a whole stale object after an offline edit
/// would reset fields another device changed meanwhile, so a device queues
/// and sends only its own edits, merged onto the row it reads just before
/// writing (the same per-field merge Recall Hub's `serializePrefsPatch` does).
///
/// Each applied field also records its edit time under [editedAtKey] in the
/// row. A queued edit that is older than the edit already stored for the same
/// field is skipped, so a late offline change never beats a newer one. Writers
/// that do not stamp cannot order their edits against other devices. An
/// unstamped replay leaves fields with a stored edit time alone.
///
/// Field keys are the row's JSON keys, plus `per_deck:<deckId>` for each deck
/// override; a null per-deck value removes that override.
class RecallPrefsPatch {
  static const editedAtKey = 'edited_at';
  static const _format = 2;
  static const _deckPrefix = 'per_deck:';
  static const _newLimitKey = 'new_limit_default';
  static const _retentionKey = 'desired_retention';
  static const _orderKey = 'new_order';

  /// How far ahead of this device's clock a stored edit time may be and still
  /// count as a real, newer edit (ordinary clock drift between devices).
  static const futureTolerance = Duration(minutes: 5);

  /// Field key → JSON value to store.
  final Map<String, Object?> values;

  /// Field key → when this device made that edit (UTC).
  final Map<String, DateTime> editedAt;

  final bool _replacesDeckOverrides;

  const RecallPrefsPatch._(
    this.values,
    this.editedAt, {
    bool replacesDeckOverrides = false,
  }) : _replacesDeckOverrides = replacesDeckOverrides;

  static const empty = RecallPrefsPatch._({}, {});

  bool get isEmpty => values.isEmpty;

  /// The fields that differ between [before] and [after], stamped [at].
  factory RecallPrefsPatch.between(
    RecallPrefs before,
    RecallPrefs after,
    DateTime at,
  ) {
    final values = <String, Object?>{};
    if (before.newLimitDefault != after.newLimitDefault) {
      values[_newLimitKey] = after.newLimitDefault;
    }
    if (before.desiredRetention != after.desiredRetention) {
      values[_retentionKey] = after.desiredRetention;
    }
    if (before.newOrder != after.newOrder) {
      values[_orderKey] = after.newOrder.key;
    }
    final decks = {...before.perDeck.keys, ...after.perDeck.keys};
    for (final deckId in decks) {
      final limit = after.perDeck[deckId];
      if (before.perDeck[deckId] != limit) {
        values['$_deckPrefix$deckId'] = limit;
      }
    }
    final stamp = at.toUtc();
    return RecallPrefsPatch._(values, {
      for (final key in values.keys) key: stamp,
    });
  }

  /// Every field of [value] with no edit time: how a whole settings object
  /// queued by an older build is replayed. Such a record cannot say which
  /// fields its owner changed, so it still sets all of them and removes
  /// missing deck overrides when they have no stored edit time. [edits]
  /// carries changes made on this build after it loaded the legacy record.
  factory RecallPrefsPatch.wholeValue(
    RecallPrefs value, {
    RecallPrefsPatch edits = empty,
  }) => RecallPrefsPatch._(
    {
      _newLimitKey: value.newLimitDefault,
      _retentionKey: value.desiredRetention,
      _orderKey: value.newOrder.key,
      for (final entry in value.perDeck.entries)
        '$_deckPrefix${entry.key}': entry.value,
      ...edits.values,
    },
    edits.editedAt,
    replacesDeckOverrides: true,
  );

  /// This patch with [newer]'s fields laid over it.
  RecallPrefsPatch followedBy(RecallPrefsPatch newer) => RecallPrefsPatch._(
    {...values, ...newer.values},
    {...editedAt, ...newer.editedAt},
  );

  /// This patch without the fields [acknowledged] already delivered with the
  /// same value and edit time. A field edited again meanwhile stays queued.
  RecallPrefsPatch without(RecallPrefsPatch acknowledged) {
    final rest = <String, Object?>{};
    final restAt = <String, DateTime>{};
    for (final entry in values.entries) {
      final key = entry.key;
      final delivered =
          acknowledged.values.containsKey(key) &&
          acknowledged.values[key] == entry.value &&
          acknowledged.editedAt[key] == editedAt[key];
      if (delivered) continue;
      rest[key] = entry.value;
      final at = editedAt[key];
      if (at != null) restAt[key] = at;
    }
    return RecallPrefsPatch._(rest, restAt);
  }

  /// [stored] (the row's current JSON, or null when absent) with this patch's
  /// fields merged in. Unknown keys and every field this patch does not name
  /// are kept as stored, except missing deck overrides in a legacy snapshot.
  /// An unstamped edit leaves stamped fields alone. When both edits have a
  /// time, the stored value wins if it is newer. A stored edit time more than
  /// [futureTolerance] after [now] is not trusted to be newer.
  Map<String, dynamic> applyTo(Object? stored, {required DateTime now}) {
    final latestTrusted = now.toUtc().add(futureTolerance);
    final row = stored is Map
        ? Map<String, dynamic>.from(stored)
        : <String, dynamic>{};
    final storedStamps = row[editedAtKey] is Map
        ? Map<String, dynamic>.from(row[editedAtKey] as Map)
        : <String, dynamic>{};
    final stamps = Map<String, dynamic>.from(storedStamps);
    Map<String, dynamic>? perDeck;

    final storedDecks = row['per_deck'];
    final edits = _replacesDeckOverrides && storedDecks is Map
        ? {
            for (final id in storedDecks.keys.whereType<String>())
              if (int.tryParse(id) != null) '$_deckPrefix$id': null,
            ...values,
          }
        : values;
    for (final entry in edits.entries) {
      final key = entry.key;
      final deckKey = key.startsWith(_deckPrefix)
          ? key.substring(_deckPrefix.length)
          : null;
      // A stored override can use a noncanonical key like "05". Compare its
      // canonical stamp, but remove the override by its stored key.
      final stampKey = deckKey == null
          ? key
          : '$_deckPrefix${int.parse(deckKey)}';
      final ours = editedAt[stampKey] ?? editedAt[key];
      final raw = storedStamps[stampKey] ?? storedStamps[key];
      final theirs = raw is String ? DateTime.tryParse(raw) : null;
      if (theirs != null &&
          (ours == null ||
              (!theirs.isAfter(latestTrusted) && theirs.isAfter(ours)))) {
        continue;
      }
      if (deckKey != null) {
        perDeck ??= storedDecks is Map
            ? Map<String, dynamic>.from(storedDecks)
            : <String, dynamic>{};
        final existing = perDeck[deckKey];
        final deck = existing is Map
            ? Map<String, dynamic>.from(existing)
            : <String, dynamic>{};
        if (entry.value == null) {
          deck.remove('new_limit');
          if (deck.isEmpty) {
            perDeck.remove(deckKey);
          } else {
            perDeck[deckKey] = deck;
          }
        } else {
          perDeck[deckKey] = {...deck, 'new_limit': entry.value};
        }
      } else {
        row[key] = entry.value;
      }
      if (ours != null) stamps[stampKey] = ours.toUtc().toIso8601String();
    }
    if (perDeck != null) row['per_deck'] = perDeck;
    if (stamps.isNotEmpty) row[editedAtKey] = stamps;
    return row;
  }

  Map<String, dynamic> toJson() => {
    'v': _format,
    'values': values,
    editedAtKey: {
      for (final entry in editedAt.entries)
        entry.key: entry.value.toUtc().toIso8601String(),
    },
  };

  /// Parses a stored patch; throws [FormatException] when it is malformed.
  static RecallPrefsPatch fromJson(Map<dynamic, dynamic> json) {
    final rawValues = json['values'];
    final rawStamps = json[editedAtKey];
    if (json['v'] != _format || rawValues is! Map || rawStamps is! Map) {
      throw const FormatException('Pending settings patch is malformed.');
    }
    final values = <String, Object?>{};
    for (final entry in rawValues.entries) {
      final key = entry.key;
      final value = entry.value;
      final valid = switch (key) {
        _newLimitKey || _retentionKey => value is num && value.isFinite,
        _orderKey => value is String,
        String() when key.startsWith(_deckPrefix) =>
          int.tryParse(key.substring(_deckPrefix.length)) != null &&
              (value == null || value is int),
        _ => false,
      };
      if (!valid) {
        throw const FormatException('Pending settings patch is malformed.');
      }
      values[key as String] = value;
    }
    final editedAt = <String, DateTime>{};
    for (final entry in rawStamps.entries) {
      final at = entry.value is String
          ? DateTime.tryParse(entry.value as String)
          : null;
      if (entry.key is! String || at == null) {
        throw const FormatException('Pending settings patch is malformed.');
      }
      if (values.containsKey(entry.key)) editedAt[entry.key as String] = at;
    }
    return RecallPrefsPatch._(values, editedAt);
  }
}
