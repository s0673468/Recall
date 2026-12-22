import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/app/launch_picture.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';
import 'package:house_style/house_style.dart';

/// The page may only start moving once the phone's own letter is off it.
void main() {
  late Completer<void> gone;
  var taps = 0;

  Future<void> open(
    WidgetTester tester, {
    bool fromIcon = true,
    bool missed = false,
  }) async {
    HouseOpening.resetForTest();
    gone = Completer();
    taps = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      LaunchPicture.channel,
      (call) async => switch (call.method) {
        'fromIcon' => fromIcon,
        'gone' => await gone.future,
        _ => throw MissingPluginException(),
      },
    );
    final launch = LaunchPicture();
    await launch.known;
    if (missed) launch.missed();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildRecallTheme(RecallPalette.night),
        builder: (context, child) =>
            RecallOpening(launch: launch, child: child!),
        home: Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => taps++,
              child: const Text('A page'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The drawing on top of the page, there for as long as the opening lasts.
  final drawing = find.descendant(
    of: find.byType(HouseOpening),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter.runtimeType.toString() == '_OpeningPainter',
    ),
  );

  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('waits for the phone, then moves for its full length', (
    tester,
  ) async {
    await open(tester);
    await tester.pump(const Duration(milliseconds: 800));
    expect(drawing, findsOneWidget);

    gone.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(HsMotion.opening ~/ 2);
    expect(drawing, findsOneWidget, reason: 'The wait took none of it.');
    await tester.pumpAndSettle();
    expect(drawing, findsNothing);
  }, variant: android);

  testWidgets('a touch goes through and ends it, even while it waits', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('A page'));
    await tester.pump();
    expect(taps, 1);
    expect(drawing, findsNothing);
    gone.complete();
    await tester.pumpAndSettle();
  }, variant: android);

  testWidgets('a reminder or the widget goes straight to the page', (
    tester,
  ) async {
    await open(tester, fromIcon: false);
    expect(drawing, findsNothing);
    gone.complete();
  }, variant: android);

  testWidgets('a slow start does not bring the letter back', (tester) async {
    await open(tester, missed: true);
    expect(drawing, findsNothing);
    gone.complete();
  }, variant: android);

  testWidgets('elsewhere there is no picture to wait for', (tester) async {
    await open(tester);
    await tester.pump(HsMotion.opening);
    await tester.pumpAndSettle();
    expect(drawing, findsNothing);
    expect(gone.isCompleted, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
