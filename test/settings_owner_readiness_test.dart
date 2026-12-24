import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';

void main() {
  testWidgets('Settings only exposes controls after its owner is ready', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const owner = 'synthetic-owner';
    SharedPreferences.setMockInitialValues({
      RecallPrefsController.localKeyForOwner(owner): '{"new_limit_default":7}',
    });
    final api = FakeRecallApi([])
      ..reviewStabilities = List.filled(100, 10)
      ..user = testUser(owner);
    final gate = Completer<SharedPreferences>();
    final prefs = RecallPrefsController(
      api: api,
      prefsLoader: () => gate.future,
    );
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      prefs: prefs,
    );
    addTearDown(prefs.dispose);
    addTearDown(controller.dispose);
    final activate = prefs.activateOwner(owner);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
        home: SettingsScreen(
          ownerId: owner,
          prefs: prefs,
          controller: controller,
        ),
      ),
    );
    expect(find.text('Settings'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    expect(find.text('Getting your study settings.'), findsOneWidget);
    expect(find.byTooltip('More: New cards a day'), findsNothing);

    gate.complete(await SharedPreferences.getInstance());
    await activate;
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsOneWidget);
    // What it costs stands under it and follows the thumb; nothing is saved
    // until it lets go.
    expect(find.text('90'), findsOneWidget);
    expect(find.text('About 10 cards a day'), findsOneWidget);
    tester.widget<Slider>(find.byType(Slider)).onChanged!(.95);
    await tester.pumpAndSettle();
    expect(find.text('95'), findsOneWidget);
    expect(find.text('About 10 cards a day'), findsNothing);
    expect(
      find.textContaining(RegExp(r'^About \d+ cards a day$')),
      findsOneWidget,
    );
    expect(api.savedRecallPrefs, isEmpty);
    final increase = find.byTooltip('More: New cards a day');
    await tester.ensureVisible(increase);
    await tester.pumpAndSettle();
    await tester.tap(increase);
    await tester.pumpAndSettle();
    expect(prefs.value.newLimitDefault, 8);
    expect(api.savedRecallPrefs.single['new_limit_default'], 8);

    // Held down it keeps going, and only the number he stops at is saved.
    api.savedRecallPrefs.clear();
    final hold = await tester.startGesture(tester.getCenter(increase));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 110));
    }
    expect(api.savedRecallPrefs, isEmpty);
    await hold.up();
    await tester.pumpAndSettle();
    expect(prefs.value.newLimitDefault, greaterThan(10));
    expect(
      api.savedRecallPrefs.single['new_limit_default'],
      prefs.value.newLimitDefault,
    );

    // Held all the way down it stops at nought, and nought is saved too.
    api.savedRecallPrefs.clear();
    final down = await tester.startGesture(
      tester.getCenter(find.byTooltip('Fewer: New cards a day')),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 220));
    }
    expect(api.savedRecallPrefs, isEmpty);
    await down.up();
    await tester.pumpAndSettle();
    expect(prefs.value.newLimitDefault, 0);
    expect(api.savedRecallPrefs.single['new_limit_default'], 0);
    await tester.tap(increase);
    await tester.pumpAndSettle();
    expect(prefs.value.newLimitDefault, 1);

    api.user = testUser('other-owner');
    await prefs.activateOwner('other-owner');
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsNothing);
    expect(
      find.text('Sign in again to see your study settings.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
