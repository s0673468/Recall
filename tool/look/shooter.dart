import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:health_anki_flutter/app/recall_app.dart';
import 'package:health_anki_flutter/app/recall_dependencies.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/theme/recall_type.dart';

import '../../test/support/recall_acceptance_fixture.dart';
import 'demo_content.dart';

/// Photographs the real app on the invented library. Not part of the test
/// suite: run `tool/look/shoot`, which writes pictures to a folder you name.
typedef Device = ({
  String name,
  Size size,
  double ratio,
  EdgeInsets padding,
  TargetPlatform platform,
});

const cover = (
  name: 'cover',
  size: Size(388, 900),
  ratio: 2.625,
  padding: EdgeInsets.only(top: 36, bottom: 22),
  platform: TargetPlatform.android,
);
const inner = (
  name: 'inner',
  size: Size(884, 790),
  ratio: 2.0,
  padding: EdgeInsets.only(top: 32, bottom: 22),
  platform: TargetPlatform.android,
);
const innerTall = (
  name: 'inner-tall',
  size: Size(790, 884),
  ratio: 2.0,
  padding: EdgeInsets.only(top: 32, bottom: 22),
  platform: TargetPlatform.android,
);
const lying = (
  name: 'lying',
  size: Size(900, 388),
  ratio: 2.625,
  padding: EdgeInsets.only(left: 36, bottom: 22),
  platform: TargetPlatform.android,
);
const laptop = (
  name: 'laptop',
  size: Size(1440, 860),
  ratio: 1.5,
  padding: EdgeInsets.zero,
  platform: TargetPlatform.linux,
);

final _out = Platform.environment['RECALL_LOOK_OUT'] ?? 'build/look';
final _boundary = GlobalKey();

Future<void> loadLookFonts() async {
  final manifest =
      json.decode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final family in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(family['family'] as String);
    for (final font in (family['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
  await loadRecallFonts();
  // The machine's own mono and symbol faces stand in for Android's.
  for (final (family, path) in const [
    ('monospace', '/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf'),
    ('sans-serif', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
  ]) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = file.readAsBytesSync();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
  }
}

Future<void> savePicture(WidgetTester tester, GlobalKey key, String name) =>
    tester.runAsync(() async {
      final sheet =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await sheet.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      File('$_out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });

class Look {
  final WidgetTester tester;
  final Device device;
  final String prefix;
  late final RecallDependencies deps;

  Look(this.tester, this.device, {this.prefix = ''});

  Future<void> open({
    int due = 14,
    double textScale = 1,
    AcceptanceScenario scenario = AcceptanceScenario.rich,
    DateTime? now,
    bool opening = false,
    SanitizedRecallDataset? library,
  }) async {
    // These pictures are made by the test tool.
    // ignore: invalid_use_of_visible_for_testing_member
    if (opening) HouseOpening.resetForTest();
    debugDefaultTargetPlatformOverride = device.platform;
    // Phone-only plugins have nothing to answer them here.
    for (final channel in const [
      'com.llfbandit.app_links/messages',
      'com.german.ankiReview/widget',
      'com.llfbandit.app_links/events',
    ]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (_) async => null,
      );
    }
    final view = tester.view;
    view.devicePixelRatio = device.ratio;
    view.physicalSize = device.size * device.ratio;
    final p = device.padding * device.ratio;
    view.padding = FakeViewPadding(left: p.left, top: p.top, bottom: p.bottom);
    view.viewPadding = FakeViewPadding(
      left: p.left,
      top: p.top,
      bottom: p.bottom,
    );
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    // Today, because what he missed is kept by the real clock.
    final today = DateTime.now();
    final at = now ?? DateTime.utc(today.year, today.month, today.day, 21, 40);
    deps = await createSanitizedAcceptanceDependencies(
      scenario: scenario,
      now: at,
      // Undo waits as long as it does on the phone.
      reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
      library:
          library ??
          (scenario == AcceptanceScenario.rich
              ? demoLibrary(now: at, due: due)
              : null),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundary,
        child: RecallApp(dependencies: deps),
      ),
    );
    // The clock stands still, so the opening is at its very first picture.
    opening ? await load() : await settle();
  }

  /// Lets reads and writes finish without moving the clock.
  Future<void> load() async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
  }

  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> tap(Object target) async {
    final finder = target is Finder ? target : find.text(target as String);
    await tester.tap(finder.first, warnIfMissed: false);
    await settle();
  }

  /// Scrolls the page in front back to its start.
  Future<void> toTop() async {
    for (final state in tester.stateList<ScrollableState>(
      find.byType(Scrollable).hitTestable(),
    )) {
      if (state.position.axis == Axis.vertical) state.position.jumpTo(0);
    }
    await settle();
  }

  /// Scrolls the page in front, or the one [of] names, to its very end.
  Future<void> toEnd({Finder? of}) async {
    for (var i = 0; i < 6; i++) {
      final scrolls = of ?? find.byType(Scrollable).hitTestable();
      for (final state in tester.stateList<ScrollableState>(scrolls)) {
        final position = state.position;
        if (position.axis == Axis.vertical) {
          position.jumpTo(position.maxScrollExtent);
        }
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    await settle();
  }

  Future<void> shot(String name) async {
    final boundary =
        _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: device.ratio);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final file = File('$_out/$prefix$name-${device.name}.png');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  void write(String name, String text) =>
      File('$_out/$name').writeAsStringSync(text);

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    deps.dispose();
    await tester.pump(const Duration(seconds: 90));
    debugDefaultTargetPlatformOverride = null;
  }
}
