import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs_patch.dart';

import 'support/prefs_rows.dart';

// Found by the offline-edits bug hunt (2026-12-01, OFF-1). Invented owner and
// settings only; the fakes below are the single `user_settings` row shared by
// two devices.
class _SharedCloud {
  RecallPrefs row = const RecallPrefs();
}

class _DeviceApi with FakeRecallPrefsMerge {
  _DeviceApi(this.cloud);
  final _SharedCloud cloud;
  bool offline = false;

  @override
  User get currentUser => User(
    id: 'synthetic-owner',
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: '2026-10-21T00:00:00Z',
  );

  @override
  Future<Map<String, dynamic>?> fetchRecallPrefs() async {
    if (offline) throw Exception('offline');
    return cloud.row.toJson();
  }

  @override
  Future<void> writePrefsRow(Map<String, dynamic> value) async {
    if (offline) throw Exception('offline');
    cloud.row = RecallPrefs.fromJson(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The raw JSON row, so edit times and keys other writers keep are visible.
class _RawRowApi with FakeRecallPrefsMerge {
  Map<String, dynamic>? row;
  bool offline = false;

  @override
  User get currentUser => User(
    id: 'synthetic-owner',
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: '2026-10-21T00:00:00Z',
  );

  @override
  Future<Map<String, dynamic>?> fetchRecallPrefs() async {
    if (offline) throw Exception('offline');
    final current = row;
    return current == null
        ? null
        : jsonDecode(jsonEncode(current)) as Map<String, dynamic>;
  }

  @override
  Future<void> writePrefsRow(Map<String, dynamic> value) async {
    if (offline) throw Exception('offline');
    row = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'synthetic-owner';

  test('an offline retention edit does not revert another '
      "device's new-card limit change", () async {
    // Device A starts synced with the cloud defaults.
    SharedPreferences.setMockInitialValues({
      RecallPrefsController.localKeyForOwner(owner): jsonEncode(
        const RecallPrefs().toJson(),
      ),
    });
    final cloud = _SharedCloud();
    final phone = _DeviceApi(cloud);
    final controller = RecallPrefsController(api: phone);
    addTearDown(controller.dispose);
    await controller.activateOwner(owner);

    // Phone goes offline and changes only the retention slider.
    phone.offline = true;
    await controller.update(controller.value.copyWith(desiredRetention: 0.85));

    // Meanwhile the browser (online) changes only the daily new-card limit.
    cloud.row = cloud.row.copyWith(newLimitDefault: 50);

    // Phone reconnects and replays its pending settings.
    phone.offline = false;
    await controller.syncOwner();

    // Both independent edits should survive. Observed: the phone replays
    // its whole stale object and the browser's limit 50 is reset to 20.
    expect(cloud.row.desiredRetention, 0.85);
    expect(
      cloud.row.newLimitDefault,
      50,
      reason: "the other device's new-card limit was silently overwritten",
    );
  });

  group('per-field replay', () {
    final morning = DateTime.utc(2026, 12, 1, 9);
    final noon = DateTime.utc(2026, 12, 1, 12);
    final evening = DateTime.utc(2026, 12, 1, 18);
    // The phone's clock: the edit time, then the time it reconnects.
    late DateTime phoneNow;

    Future<RecallPrefsController> offlinePhoneEdit(
      _RawRowApi api,
      DateTime at,
      RecallPrefs Function(RecallPrefs) edit,
    ) async {
      SharedPreferences.setMockInitialValues({
        // The phone last synced the row as it is now.
        RecallPrefsController.localKeyForOwner(owner): jsonEncode(
          RecallPrefs.fromJson(api.row).toJson(),
        ),
      });
      phoneNow = at;
      final controller = RecallPrefsController(api: api, clock: () => phoneNow);
      addTearDown(controller.dispose);
      await controller.activateOwner(owner);
      api.offline = true;
      await controller.update(edit(controller.value));
      return controller;
    }

    // Another Recall device's online edit, stamped with its own clock.
    void otherDeviceEdit(_RawRowApi api, RecallPrefs next, DateTime at) {
      final current = RecallPrefs.fromJson(api.row);
      api.row = RecallPrefsPatch.between(
        current,
        next,
        at,
      ).applyTo(api.row, now: at);
    }

    test('an older offline edit does not beat a newer edit of the same '
        'field', () async {
      final api = _RawRowApi()..row = const RecallPrefs().toJson();
      final phone = await offlinePhoneEdit(
        api,
        morning,
        (value) => value.copyWith(desiredRetention: 0.85),
      );
      otherDeviceEdit(api, const RecallPrefs(desiredRetention: 0.95), noon);

      phoneNow = evening;
      api.offline = false;
      await phone.syncOwner();

      expect(RecallPrefs.fromJson(api.row).desiredRetention, 0.95);
      expect(phone.value.desiredRetention, 0.95);
      final storage = await SharedPreferences.getInstance();
      expect(
        storage.getString(RecallPrefsController.pendingKeyForOwner(owner)),
        isNull,
      );
    });

    test('a newer offline edit still beats an older stored edit', () async {
      final api = _RawRowApi()..row = const RecallPrefs().toJson();
      otherDeviceEdit(api, const RecallPrefs(desiredRetention: 0.95), noon);
      final phone = await offlinePhoneEdit(
        api,
        evening,
        (value) => value.copyWith(desiredRetention: 0.85),
      );

      api.offline = false;
      await phone.syncOwner();

      expect(RecallPrefs.fromJson(api.row).desiredRetention, 0.85);
      expect(
        (api.row![RecallPrefsPatch.editedAtKey] as Map)['desired_retention'],
        evening.toIso8601String(),
      );
    });

    test("another device's deck overrides and unknown keys survive", () async {
      final api = _RawRowApi()
        ..row = {
          ...const RecallPrefs(perDeck: {3: 5, 4: 6}).toJson(),
          'written_by_another_client': true,
        };
      final phone = await offlinePhoneEdit(
        api,
        morning,
        (value) => value.withDeckOverride(7, 10).withDeckOverride(4, null),
      );
      // Meanwhile another device changes deck 3 and the default limit.
      otherDeviceEdit(
        api,
        const RecallPrefs(newLimitDefault: 40, perDeck: {3: 8, 4: 6}),
        noon,
      );

      api.offline = false;
      await phone.syncOwner();

      final cloud = RecallPrefs.fromJson(api.row);
      expect(cloud.perDeck, {3: 8, 7: 10});
      expect(cloud.newLimitDefault, 40);
      expect(api.row!['written_by_another_client'], isTrue);
      expect(phone.value, cloud);
    });

    test('an edit made while a replay is in flight stays queued', () async {
      final api = _RawRowApi()..row = const RecallPrefs().toJson();
      final phone = await offlinePhoneEdit(
        api,
        morning,
        (value) => value.copyWith(desiredRetention: 0.85),
      );
      api.offline = false;
      final replay = phone.syncOwner();
      await phone.update(phone.value.copyWith(newLimitDefault: 12));
      await replay;
      await phone.syncOwner();

      final cloud = RecallPrefs.fromJson(api.row);
      expect(cloud.desiredRetention, 0.85);
      expect(cloud.newLimitDefault, 12);
      final storage = await SharedPreferences.getInstance();
      expect(
        storage.getString(RecallPrefsController.pendingKeyForOwner(owner)),
        isNull,
      );
    });

    test('a stored edit time from a clock running ahead does not lock the '
        'field', () async {
      final api = _RawRowApi()..row = const RecallPrefs().toJson();
      // A device whose clock is a day ahead edits retention.
      otherDeviceEdit(
        api,
        const RecallPrefs(desiredRetention: 0.95),
        evening.add(const Duration(days: 1)),
      );
      final phone = await offlinePhoneEdit(
        api,
        evening,
        (value) => value.copyWith(desiredRetention: 0.85),
      );

      api.offline = false;
      await phone.syncOwner();

      expect(RecallPrefs.fromJson(api.row).desiredRetention, 0.85);
    });

    test('a whole-object record from an older build keeps its deck removal '
        'after the upgrade', () async {
      // The older build removed deck 5's override offline and queued the
      // whole object; the cloud still has deck 5.
      const oldBuildValue = RecallPrefs(perDeck: {6: 4});
      final api = _RawRowApi()
        ..row = {
          ...const RecallPrefs().toJson(),
          'per_deck': {'5': 9, '05': 9, '6': 4},
        };
      final pendingKey = RecallPrefsController.pendingKeyForOwner(owner);
      SharedPreferences.setMockInitialValues({
        RecallPrefsController.localKeyForOwner(owner): jsonEncode(
          oldBuildValue.toJson(),
        ),
        pendingKey: jsonEncode(oldBuildValue.toJson()),
      });
      final phone = RecallPrefsController(api: api, clock: () => evening);
      addTearDown(phone.dispose);
      await phone.activateOwner(owner);
      expect(phone.value, oldBuildValue);

      // After the upgrade, still offline, the user changes retention.
      api.offline = true;
      await phone.update(phone.value.copyWith(desiredRetention: 0.85));
      final storage = await SharedPreferences.getInstance();
      final pending = jsonDecode(storage.getString(pendingKey)!) as Map;
      expect(pending.remove('pending_legacy_edits'), {
        'v': 2,
        'values': {'desired_retention': 0.85},
        'edited_at': {'desired_retention': evening.toIso8601String()},
      });
      expect(
        pending,
        oldBuildValue.copyWith(desiredRetention: 0.85).toJson(),
        reason: 'the record stays a whole object, removal included',
      );

      api.offline = false;
      await phone.syncOwner();

      final synced = RecallPrefs.fromJson(api.row);
      expect(synced.perDeck, {6: 4});
      expect(synced.desiredRetention, 0.85);
      expect(storage.getString(pendingKey), isNull);
    });
  });
}
