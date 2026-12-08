import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs_patch.dart';

const _old = '2026-12-08T10:00:00.123Z';
const _future = '2026-12-08T11:00:00.123Z';
final _now = DateTime.utc(2026, 12, 8, 10, 15);

RecallPrefsPatch _unstamped(Map<String, Object?> values) =>
    RecallPrefsPatch.fromJson({'v': 2, 'values': values, 'edited_at': {}});

void main() {
  test(
    'future stamps protect legacy and unstamped edits but yield to timed edits',
    () {
      const local = RecallPrefs(desiredRetention: .85, perDeck: {5: 12});
      final row = {
        ...const RecallPrefs(desiredRetention: .95).toJson(),
        'per_deck': {
          '05': {'new_limit': 8},
        },
        'edited_at': {'desired_retention': _future, 'per_deck:05': _future},
      };
      expect(RecallPrefsPatch.wholeValue(local).applyTo(row, now: _now), row);
      expect(
        _unstamped({
          'desired_retention': .85,
          'per_deck:5': null,
        }).applyTo(row, now: _now),
        row,
      );
      final timed = RecallPrefsPatch.between(
        const RecallPrefs(desiredRetention: .95, perDeck: {5: 8}),
        local,
        DateTime.parse(_old),
      );
      final updated = timed.applyTo(row, now: _now);
      expect(RecallPrefs.fromJson(updated), local);
      expect(updated['edited_at'], {
        'desired_retention': _old,
        'per_deck:5': _old,
      });
    },
  );

  test('an unstamped replacement does not inherit the previous edit time', () {
    final stamped = RecallPrefsPatch.between(
      const RecallPrefs(),
      const RecallPrefs(desiredRetention: .85),
      DateTime.parse(_old),
    );
    final replay = stamped.followedBy(_unstamped({'desired_retention': .87}));
    expect(replay.applyTo({}, now: _now), {'desired_retention': .87});
    final cloud = {
      'desired_retention': .95,
      'edited_at': {'desired_retention': _future},
    };
    expect(replay.applyTo(cloud, now: _now), cloud);
  });

  test('deck aliases compare all stamps and remove only the limit', () {
    final removal = RecallPrefsPatch.between(
      const RecallPrefs(perDeck: {5: 8}),
      const RecallPrefs(),
      _now,
    );
    const newer = '2026-12-08T10:16:00.123Z';
    final decks = {
      '5': {'new_limit': 4, 'canonical_property': true},
      '05': {'new_limit': 8, 'alias_property': true},
      '+5': 7,
      '005': 'unknown deck format',
    };
    final row = {
      'per_deck': decks,
      'edited_at': {'per_deck:5': _old, 'per_deck:05': newer},
    };
    expect(removal.applyTo(row, now: _now), row);
    final older = {
      ...row,
      'edited_at': {'per_deck:05': _old},
    };
    final updated = removal.applyTo(older, now: _now);
    expect(RecallPrefs.fromJson(updated).perDeck, isEmpty);
    expect(updated['per_deck'], {
      '5': {'canonical_property': true},
      '05': {'alias_property': true},
      '005': 'unknown deck format',
    });
    expect(updated['edited_at'], {'per_deck:5': _now.toIso8601String()});
  });
}
