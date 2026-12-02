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

class _Api extends RecallApi {
  const _Api(super.client);

  @override
  User get currentUser => testUser(_owner);
}

class _SettingsTable {
  _SettingsTable(this.row, {this.interleavings = 1});
  Map<String, dynamic>? row;
  int interleavings;
  int writes = 0;
  bool missingReceipt = false;
  final requests = <http.Request>[];

  Future<http.Response> respond(http.Request request) async {
    requests.add(request);
    final query = request.url.queryParameters;
    final rows = <Map<String, dynamic>>[];
    if (request.method == 'GET') {
      if (row != null) rows.add({'settings_value': row});
    } else {
      writes++;
      // The Hub commits a different field after the phone's GET and before
      // Postgres evaluates its write. The phone cannot see this in its read.
      if (interleavings > 0) {
        interleavings--;
        row = {...?row, 'new_limit_default': 7, 'hub_revision': writes};
      }
      final value =
          jsonDecode(request.body)['settings_value'] as Map<String, dynamic>;
      final matches = request.method == 'PATCH'
          ? query['settings_value'] == 'eq.${jsonEncode(row)}'
          : row == null ||
                !(request.headers['prefer'] ?? '').contains(
                  'ignore-duplicates',
                );
      if (matches) {
        row = value;
        rows.add(missingReceipt ? {} : {'settings_value': value});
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<RecallPrefsController> phone(_SettingsTable table) async {
    final client = SupabaseClient(
      'https://prefs.invalid',
      '',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(table.respond),
    );
    addTearDown(client.dispose);
    final controller = RecallPrefsController(api: _Api(client));
    addTearDown(controller.dispose);
    await controller.activateOwner(_owner);
    return controller;
  }

  final pending = RecallPrefsController.pendingKeyForOwner(_owner);

  for (final existing in [true, false]) {
    test(
      'interleaved Hub edit survives a phone ${existing ? 'update' : 'first insert'}',
      () async {
        final table = _SettingsTable(
          existing ? const RecallPrefs().toJson() : null,
        );
        final controller = await phone(table);
        await controller.update(const RecallPrefs(desiredRetention: .94));
        expect(table.row, containsPair('new_limit_default', 7));
        expect(table.row, containsPair('desired_retention', .94));
        expect(table.row, containsPair('hub_revision', 1));
        expect(table.writes, 2);
        expect(controller.value.newLimitDefault, 7);
        expect(
          (await SharedPreferences.getInstance()).containsKey(pending),
          isFalse,
        );
        expect(
          table.requests
              .where((r) => r.method != 'POST')
              .every((r) => r.url.queryParameters['user_id'] == 'eq.$_owner'),
          isTrue,
        );
      },
    );
  }

  test(
    'bounded conflicts keep the patch until a later sync succeeds',
    () async {
      final table = _SettingsTable(
        const RecallPrefs().toJson(),
        interleavings: 10,
      );
      final controller = await phone(table);
      await controller.update(const RecallPrefs(desiredRetention: .94));
      final storage = await SharedPreferences.getInstance();
      expect(storage.containsKey(pending), isTrue);
      expect(table.writes, inInclusiveRange(1, 3));
      expect(table.row!['desired_retention'], .9);
      table.interleavings = 0;
      await controller.syncOwner();
      expect(table.row!['desired_retention'], .94);
      expect(table.row!['new_limit_default'], 7);
      expect(storage.containsKey(pending), isFalse);
    },
  );

  test(
    'a committed write with a malformed receipt stays pending and can retry',
    () async {
      final table = _SettingsTable(null, interleavings: 0)
        ..missingReceipt = true;
      final controller = await phone(table);
      await controller.update(const RecallPrefs(desiredRetention: .94));
      final storage = await SharedPreferences.getInstance();
      expect(table.row!['desired_retention'], .94);
      expect(storage.containsKey(pending), isTrue);
      table.missingReceipt = false;
      await controller.syncOwner();
      expect(storage.containsKey(pending), isFalse);
    },
  );
}
