import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

import 'support/recall_test_harness.dart' show FakeRecallApi, testUser;

const _owner = 'synthetic-owner';
const _older = '2026-12-08T10:00:00.123Z';
const _hub = '2026-12-08T10:05:00.123Z';
const _newer = '2026-12-08T10:10:00.123Z';
final _reconnect = DateTime.utc(2026, 12, 8, 10, 15);
final _pendingKey = RecallPrefsController.pendingKeyForOwner(_owner);
final _mirrorKey = RecallPrefsController.localKeyForOwner(_owner);

class _Api extends RecallApi {
  _Api(super.client);

  String? owner = _owner;

  @override
  User? get currentUser => owner == null ? null : testUser(owner!);
}

class _DelayedReadApi extends FakeRecallApi {
  _DelayedReadApi() : super([]) {
    user = testUser(_owner);
  }

  final started = Completer<void>();
  final response = Completer<Map<String, dynamic>>();
  String? requestedOwner;

  @override
  Future<Map<String, dynamic>?> fetchRecallPrefs({String? ownerId}) {
    requestedOwner = ownerId;
    started.complete();
    return response.future;
  }
}

/// Emulates just the settings row. Its PATCH only succeeds if the JSON still
/// matches what the caller read. POST models the old unconditional upsert.
class _SettingsRow {
  Map<String, dynamic> row = const RecallPrefs().toJson();
  Map<String, dynamic>? interleavedHubRow;
  bool offline = false;
  Future<void> Function()? beforeRead;
  Future<void> Function()? beforeReceipt;
  final methods = <String>[];

  Future<http.Response> respond(http.Request request) async {
    methods.add(request.method);
    if (offline) throw http.ClientException('synthetic offline');
    expect(request.url.path, '/rest/v1/user_settings');
    final rows = <Map<String, dynamic>>[];
    if (request.method == 'GET') {
      await beforeRead?.call();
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
        await beforeReceipt?.call();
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
            perDeck: {7: 8, 8: 10, 9: 6, 11: 4},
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
    'a signed-out compatibility update only writes the local mirror',
    () async {
      SharedPreferences.setMockInitialValues({});
      final hubRow = _row(const RecallPrefs(desiredRetention: .95), {
        'desired_retention': _hub,
      });
      final table = _SettingsRow()..row = hubRow;
      final phone = _phone(table, () => _reconnect);
      (phone.api as _Api).owner = null;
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

  test('a legacy retention replay preserves unfamiliar deck data', () async {
    final decks = {
      '11': {'new_limit': 4},
      '12': 'unknown deck format',
      '13': {'other_setting': true},
    };
    SharedPreferences.setMockInitialValues({
      _pendingKey: jsonEncode(
        const RecallPrefs(desiredRetention: .85).toJson(),
      ),
    });
    final table = _SettingsRow()..row['per_deck'] = decks;
    final phone = _phone(table, () => _reconnect);
    await phone.activateOwner(_owner);
    await phone.syncOwner();

    expect(table.row['desired_retention'], .85);
    expect(table.row['per_deck'], decks);
  });

  test('receipt retires the legacy snapshot and rebases newer edits', () async {
    final legacy = {
      ...const RecallPrefs(desiredRetention: .85, perDeck: {9: 6}).toJson(),
      'pending_legacy_edits': {
        'v': 2,
        'values': {'per_deck:9': 6},
        'edited_at': {'per_deck:9': _older},
      },
    };
    final before = const RecallPrefs(desiredRetention: .90).toJson();
    SharedPreferences.setMockInitialValues({_pendingKey: jsonEncode(legacy)});
    final table = _SettingsRow()
      ..row = {
        ...before,
        'new_order': 'random',
        'edited_at': {'new_order': _hub},
      };
    final firstAccepted = Completer<void>();
    final firstReceipt = Completer<void>();
    final secondRead = Completer<void>();
    final allowSecondRead = Completer<void>();
    table.beforeReceipt = () async {
      table.beforeReceipt = null;
      firstAccepted.complete();
      await firstReceipt.future;
    };
    final phone = _phone(table, () => _reconnect);
    await phone.activateOwner(_owner);
    final first = phone.syncOwner();
    await firstAccepted.future;

    final second = phone.update(phone.value.copyWith(newLimitDefault: 29));
    final storage = await SharedPreferences.getInstance();
    await Future<void>.delayed(Duration.zero);
    final inFlight = jsonDecode(storage.getString(_pendingKey)!) as Map;
    expect(inFlight['pending_legacy_edits']['values'], {
      'per_deck:9': 6,
      'new_limit_default': 29,
    });
    table.beforeRead = () async {
      secondRead.complete();
      await allowSecondRead.future;
    };
    // An older client writes unstamped retention after the first write.
    table.row = {...table.row, 'desired_retention': .94};
    firstReceipt.complete();
    await first;
    await secondRead.future;
    final queued = jsonDecode(storage.getString(_pendingKey)!) as Map;
    allowSecondRead.complete();
    await second;

    expect(queued.keys, contains('pending_patch'));
    expect(queued.keys, isNot(contains('pending_legacy_edits')));
    expect(queued['new_order'], 'random');
    expect(queued['pending_patch']['values'], {'new_limit_default': 29});
    expect(table.row['desired_retention'], .94);
    expect(table.row['new_limit_default'], 29);
    expect(phone.value.desiredRetention, .94);
    expect(storage.getString(_pendingKey), isNull);
  });

  test('signed-in edits wait for initial owner hydration', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    final table = _SettingsRow()..offline = true;
    final phone = _phone(table, () => _reconnect);
    const local = RecallPrefs(newLimitDefault: 29);

    await phone.update(local);
    expect(phone.value, const RecallPrefs());
    expect(storage.getString(RecallPrefsController.localKey), isNull);
    expect(storage.getString(_pendingKey), isNull);

    await phone.activateOwner(_owner);
    await phone.update(local);
    expect(phone.value, local);
    expect(storage.getString(_pendingKey), isNotNull);
  });

  test(
    'a switched session cannot queue an edit for its previous owner',
    () async {
      SharedPreferences.setMockInitialValues({
        _mirrorKey: '{"new_limit_default":7}',
      });
      final storage = await SharedPreferences.getInstance();
      final table = _SettingsRow()..offline = true;
      final phone = _phone(table, () => _reconnect);
      await phone.activateOwner(_owner);
      (phone.api as _Api).owner = 'owner-b';

      await phone.update(const RecallPrefs(newLimitDefault: 31));
      expect(phone.value.newLimitDefault, 7);
      expect(storage.getString(_mirrorKey), '{"new_limit_default":7}');
      expect(storage.getString(_pendingKey), isNull);

      await phone.activateOwner('owner-b');
      await phone.update(const RecallPrefs(newLimitDefault: 31));
      expect(
        storage.getString(RecallPrefsController.pendingKeyForOwner('owner-b')),
        isNotNull,
      );
    },
  );

  test(
    'a settings response after an auth switch cannot update the old mirror',
    () async {
      SharedPreferences.setMockInitialValues({
        _mirrorKey: '{"new_limit_default":7}',
      });
      final api = _DelayedReadApi();
      final phone = RecallPrefsController(api: api);
      addTearDown(phone.dispose);
      await phone.activateOwner(_owner);
      final sync = phone.syncOwner();
      await api.started.future;
      api.user = testUser('owner-b');
      api.response.complete(const RecallPrefs(newLimitDefault: 9).toJson());
      await sync;

      final storage = await SharedPreferences.getInstance();
      expect(api.requestedOwner, _owner);
      expect(phone.value.newLimitDefault, 7);
      expect(storage.getString(_mirrorKey), '{"new_limit_default":7}');
    },
  );

  test('a retried settings read still targets its originating owner', () async {
    SharedPreferences.setMockInitialValues({
      _mirrorKey: '{"new_limit_default":7}',
    });
    final filters = <String?>[];
    late _Api api;
    final client = SupabaseClient(
      'https://prefs.invalid',
      '',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        filters.add(request.url.queryParameters['user_id']);
        if (filters.length == 1) {
          api.owner = 'owner-b';
          return http.Response('', 503);
        }
        final matches =
            filters.last == 'eq.${api.currentUser!.id}' || filters.last == null;
        return http.Response(
          matches ? '[{"settings_value":{"new_limit_default":31}}]' : '[]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);
    api = _Api(client);
    final phone = RecallPrefsController(api: api);
    addTearDown(phone.dispose);
    await phone.activateOwner(_owner);
    await phone.syncOwner();
    expect(filters, ['eq.$_owner', 'eq.$_owner']);
    expect(phone.value.newLimitDefault, 7);
  });
}
