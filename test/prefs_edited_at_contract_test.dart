import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

import 'support/recall_test_harness.dart' show testUser;

const _owner = 'synthetic-owner';
const _older = '2026-12-08T10:00:00.123Z';
const _hub = '2026-12-08T10:05:00.123Z';
const _newer = '2026-12-08T10:10:00.123Z';
final _reconnect = DateTime.utc(2026, 12, 8, 10, 15);
final _pendingKey = RecallPrefsController.pendingKeyForOwner(_owner);
final _mirrorKey = RecallPrefsController.localKeyForOwner(_owner);

class _Api extends RecallApi {
  const _Api(super.client);

  @override
  User get currentUser => testUser(_owner);
}

/// Emulates just the settings row. Its PATCH only succeeds if the JSON still
/// matches what the caller read. POST models the old unconditional upsert.
class _SettingsRow {
  Map<String, dynamic> row = const RecallPrefs().toJson();
  Map<String, dynamic>? interleavedHubRow;
  bool offline = false;
  final methods = <String>[];

  Future<http.Response> respond(http.Request request) async {
    methods.add(request.method);
    if (offline) throw http.ClientException('synthetic offline');
    expect(request.url.path, '/rest/v1/user_settings');
    final rows = <Map<String, dynamic>>[];
    if (request.method == 'GET') {
      rows.add({'settings_value': row});
    } else {
      row = interleavedHubRow ?? row;
      interleavedHubRow = null;
      final query = request.url.queryParameters;
      if (request.method == 'POST' ||
          query['settings_value'] == 'eq.${jsonEncode(row)}') {
        row =
            jsonDecode(request.body)['settings_value'] as Map<String, dynamic>;
        rows.add({'settings_value': row});
      }
    }
    return http.Response(
      jsonEncode(rows),
      200,
      headers: {'content-type': 'application/json'},
      request: request,
    );
  }
}

Map<String, dynamic> _row(RecallPrefs prefs, Map<String, String> stamps) => {
  ...prefs.toJson(),
  'edited_at': stamps,
};

RecallPrefsController _phone(_SettingsRow table, DateTime Function() clock) {
  final client = SupabaseClient(
    'https://prefs.invalid',
    '',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient(table.respond),
  );
  addTearDown(client.dispose);
  final phone = RecallPrefsController(api: _Api(client), clock: clock);
  addTearDown(phone.dispose);
  return phone;
}

Future<void> _expectReceipt(
  _SettingsRow table,
  RecallPrefsController phone,
  Map<String, dynamic> expected,
) async {
  expect(table.row, expected);
  final accepted = RecallPrefs.fromJson(expected);
  expect(phone.value, accepted);
  final storage = await SharedPreferences.getInstance();
  expect(storage.getString(_pendingKey), isNull);
  expect(jsonDecode(storage.getString(_mirrorKey)!), accepted.toJson());
}

Future<void> _retryBothFormats({
  required String androidStamp,
  required RecallPrefs androidValue,
  required Map<String, dynamic> hubRow,
  required Map<String, dynamic> expected,
}) async {
  final table = _SettingsRow()..offline = true;
  var now = DateTime.parse(androidStamp);
  SharedPreferences.setMockInitialValues({});
  final phone = _phone(table, () => now);
  await phone.activateOwner(_owner);
  await phone.update(androidValue);
  final storage = await SharedPreferences.getInstance();
  expect(storage.getString(_pendingKey), isNotNull);

  table
    ..row = hubRow
    ..offline = false;
  now = _reconnect;
  await phone.syncOwner();
  await _expectReceipt(table, phone, expected);

  // A second installation still has a pre-upgrade snapshot of the same
  // offline values. Its retry must preserve the stamps that are now stored.
  SharedPreferences.setMockInitialValues({
    _pendingKey: jsonEncode(androidValue.toJson()),
  });
  final upgraded = _phone(table, () => now);
  await upgraded.activateOwner(_owner);
  await upgraded.syncOwner();
  await _expectReceipt(table, upgraded, expected);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a newer Hub retention beats older Android and legacy retries',
    () async {
      final hubRow = _row(const RecallPrefs(desiredRetention: .95), {
        'desired_retention': _hub,
      });
      await _retryBothFormats(
        androidStamp: _older,
        androidValue: const RecallPrefs(desiredRetention: .85),
        hubRow: hubRow,
        expected: hubRow,
      );
    },
  );

  test(
    'a newer Android retention replaces the Hub value and keeps its stamp',
    () async {
      const android = RecallPrefs(desiredRetention: .85);
      await _retryBothFormats(
        androidStamp: _newer,
        androidValue: android,
        hubRow: _row(const RecallPrefs(desiredRetention: .95), {
          'desired_retention': _hub,
        }),
        expected: _row(android, {'desired_retention': _newer}),
      );
    },
  );

  test(
    'offline Android limit and newer Hub retention both survive replay',
    () async {
      await _retryBothFormats(
        androidStamp: _older,
        androidValue: const RecallPrefs(newLimitDefault: 37),
        hubRow: _row(const RecallPrefs(desiredRetention: .95), {
          'desired_retention': _hub,
        }),
        expected: _row(
          const RecallPrefs(newLimitDefault: 37, desiredRetention: .95),
          {'new_limit_default': _older, 'desired_retention': _hub},
        ),
      );
    },
  );

  for (final androidWins in [false, true]) {
    test(
      'the newer ${androidWins ? 'Android' : 'Hub'} deck limit survives replay',
      () async {
        const android = RecallPrefs(perDeck: {7: 12});
        final hubRow = _row(const RecallPrefs(perDeck: {7: 8}), {
          'per_deck:7': _hub,
        });
        await _retryBothFormats(
          androidStamp: androidWins ? _newer : _older,
          androidValue: android,
          hubRow: hubRow,
          expected: androidWins
              ? _row(android, {'per_deck:7': _newer})
              : hubRow,
        );
      },
    );
  }

  test(
    'legacy snapshots update unstamped fields and keep stamped fields',
    () async {
      const legacy = RecallPrefs(
        newLimitDefault: 37,
        desiredRetention: .85,
        perDeck: {7: 12, 9: 6},
      );
      SharedPreferences.setMockInitialValues({
        _pendingKey: jsonEncode(legacy.toJson()),
      });
      const stamps = {
        'desired_retention': _hub,
        'new_order': _hub,
        'per_deck:7': _hub,
        'per_deck:8': _hub,
      };
      final table = _SettingsRow()
        ..row = {
          ..._row(
            const RecallPrefs(
              desiredRetention: .95,
              newOrder: NewOrder.random,
              perDeck: {7: 8, 8: 10, 11: 4},
            ),
            stamps,
          ),
          'hub_metadata': true,
        };
      final phone = _phone(table, () => _reconnect);
      await phone.activateOwner(_owner);
      await phone.syncOwner();

      await _expectReceipt(table, phone, {
        ..._row(
          const RecallPrefs(
            newLimitDefault: 37,
            desiredRetention: .95,
            newOrder: NewOrder.random,
            perDeck: {7: 8, 8: 10, 9: 6},
          ),
          stamps,
        ),
        'hub_metadata': true,
      });
    },
  );

  test(
    'a fresh offline edit keeps its time alongside a legacy pending snapshot',
    () async {
      const legacy = RecallPrefs(newLimitDefault: 37, desiredRetention: .85);
      SharedPreferences.setMockInitialValues({
        _pendingKey: jsonEncode(legacy.toJson()),
      });
      final table = _SettingsRow()
        ..row = _row(
          const RecallPrefs(desiredRetention: .95, newOrder: NewOrder.random),
          {'desired_retention': _hub, 'new_order': _hub},
        )
        ..offline = true;
      final phone = _phone(table, () => DateTime.parse(_newer));
      await phone.activateOwner(_owner);
      await phone.update(phone.value.copyWith(desiredRetention: .88));

      table.offline = false;
      final restarted = _phone(table, () => _reconnect);
      await restarted.activateOwner(_owner);
      await restarted.syncOwner();

      await _expectReceipt(
        table,
        restarted,
        _row(
          const RecallPrefs(
            newLimitDefault: 37,
            desiredRetention: .88,
            newOrder: NewOrder.random,
          ),
          {'desired_retention': _newer, 'new_order': _hub},
        ),
      );
    },
  );

  test(
    'legacy replay reads again when Hub changes the row before the write',
    () async {
      SharedPreferences.setMockInitialValues({
        _pendingKey: jsonEncode(
          const RecallPrefs(newLimitDefault: 37).toJson(),
        ),
      });
      final table = _SettingsRow()
        ..interleavedHubRow = _row(const RecallPrefs(desiredRetention: .95), {
          'desired_retention': _hub,
        });
      final phone = _phone(table, () => _reconnect);
      await phone.activateOwner(_owner);
      await phone.syncOwner();

      expect(table.methods, ['GET', 'PATCH', 'GET', 'PATCH']);
      await _expectReceipt(
        table,
        phone,
        _row(const RecallPrefs(newLimitDefault: 37, desiredRetention: .95), {
          'desired_retention': _hub,
        }),
      );
    },
  );

  test(
    'an update before owner activation only writes the local mirror',
    () async {
      SharedPreferences.setMockInitialValues({});
      final hubRow = _row(const RecallPrefs(desiredRetention: .95), {
        'desired_retention': _hub,
      });
      final table = _SettingsRow()..row = hubRow;
      final phone = _phone(table, () => _reconnect);
      const local = RecallPrefs(desiredRetention: .85);
      await phone.update(local);

      expect(table.methods, isEmpty);
      expect(table.row, hubRow);
      expect(phone.value, local);
      final storage = await SharedPreferences.getInstance();
      expect(
        jsonDecode(storage.getString(RecallPrefsController.localKey)!),
        local.toJson(),
      );
    },
  );
}
