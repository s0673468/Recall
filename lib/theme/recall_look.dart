import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Dark, light, or whatever the device is set to. Dark until he picks another,
/// and kept on this device only.
abstract final class RecallLook {
  static const storageKey = 'recall_look';

  static final ValueNotifier<ThemeMode> mode = ValueNotifier(ThemeMode.dark);

  /// Read before the first frame, so the page never changes colour while the
  /// app opens. A failed read leaves it dark.
  static Future<void> load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(
        storageKey,
      );
      mode.value = ThemeMode.values.asNameMap()[saved] ?? ThemeMode.dark;
    } catch (_) {}
  }

  static Future<void> choose(ThemeMode next) async {
    mode.value = next;
    try {
      await (await SharedPreferences.getInstance()).setString(
        storageKey,
        next.name,
      );
    } catch (_) {
      // The choice still holds until the app closes.
    }
  }
}
