import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/settings/application/recall_prefs_controller.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';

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
        theme: buildHouseTheme(),
        home: SettingsScreen(
          ownerId: owner,
          prefs: prefs,
          controller: controller,
        ),
      ),
    );
    expect(find.text('Settings'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    expect(find.text('Loading study settings…'), findsOneWidget);
    expect(find.byTooltip('Increase New cards / day'), findsNothing);

    gate.complete(await SharedPreferences.getInstance());
    await activate;
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsOneWidget);
    expect(find.text('90%: about 10 a day'), findsNothing);
    await tester.ensureVisible(find.text('Scheduler details'));
    await tester.tap(find.text('Scheduler details'));
    await tester.pumpAndSettle();
    expect(find.text('90%: about 10 a day'), findsOneWidget);
    tester.widget<Slider>(find.byType(Slider)).onChanged!(.95);
    await tester.pumpAndSettle();
    expect(find.textContaining('95%: about'), findsOneWidget);
    expect(find.textContaining('· 90%: about 10'), findsOneWidget);
    expect(api.savedRecallPrefs, isEmpty);
    final increase = find.byTooltip('Increase New cards / day');
    await tester.tap(increase);
    await tester.pumpAndSettle();
    expect(prefs.value.newLimitDefault, 8);
    expect(api.savedRecallPrefs.single['new_limit_default'], 8);

    api.user = testUser('other-owner');
    await prefs.activateOwner('other-owner');
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsNothing);
    expect(
      find.text('Settings are unavailable for this session.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
