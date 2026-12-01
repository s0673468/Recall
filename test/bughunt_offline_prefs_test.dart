import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/domain/recall_prefs.dart';

// Bug hunt (offline edits, 2026-12-01). Invented owner and settings only; the
// fake below is the single `user_settings` row shared by two devices.
class _SharedCloud {
  RecallPrefs row = const RecallPrefs();
}

class _DeviceApi implements RecallApi {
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
  Future<void> saveRecallPrefs(Map<String, dynamic> value) async {
    if (offline) throw Exception('offline');
    cloud.row = RecallPrefs.fromJson(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'synthetic-owner';

  test(
    'bughunt offline: an offline retention edit does not revert another '
    "device's new-card limit change",
    () async {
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
      await controller.update(
        controller.value.copyWith(desiredRetention: 0.85),
      );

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
    },
  );
}
