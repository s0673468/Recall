import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/core/navigation/app_switcher.dart';
import 'package:health_anki_flutter/core/navigation/app_switcher_platform_stub.dart'
    as native_platform;

void main() {
  testWidgets(
    'Track switcher shows quiet feedback when no app or web fallback opens',
    (tester) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final attempts = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launch');
        attempts.add(call.arguments['url'] as String);
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppSwitcher(current: HealthWebApp.recall)),
        ),
      );
      expect(find.text('Recall'), findsNothing);
      expect(find.text('See your check-ins and study time'), findsOneWidget);
      await tester.tap(find.text('Track'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(attempts, ['track://today']);
      expect(find.text('Could not open Track.'), findsOneWidget);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  test('default public web exposes no dead Track destination', () {
    const recallBase = 'https://s0673468.github.io/Recall/';

    expect(appDestinationFromBaseUri(HealthWebApp.track, recallBase), isNull);
    expect(
      appDestinationFromBaseUri(HealthWebApp.recall, recallBase),
      recallBase,
    );
    expect(supportsAppSwitcher(isWeb: true, hasWebSibling: false), isFalse);
  });

  test('native Recall starts route resolution from its deployed web app', () {
    expect(
      native_platform.documentBaseUri(),
      'https://s0673468.github.io/Recall/',
    );
  });

  test(
    'native Track launch falls back only to an explicit HTTPS URL',
    () async {
      final attempted = <Uri>[];

      final opened = await native_platform.assignLocation(
        'https://preview.example.test/track/',
        preferredNativeUrl: HealthWebApp.track.preferredNativeUri,
        launcher: (uri) async {
          attempted.add(uri);
          return uri.scheme == 'https';
        },
      );

      expect(opened, isTrue);
      expect(attempted.map((uri) => uri.toString()), [
        'track://today',
        'https://preview.example.test/track/',
      ]);
    },
  );

  test('native Track launch stops after the installed app opens', () async {
    final attempted = <Uri>[];

    final opened = await native_platform.assignLocation(
      'https://preview.example.test/track/',
      preferredNativeUrl: HealthWebApp.track.preferredNativeUri,
      launcher: (uri) async {
        attempted.add(uri);
        return true;
      },
    );

    expect(opened, isTrue);
    expect(attempted.map((uri) => uri.toString()), ['track://today']);
  });

  test(
    'native default never falls through to an unconfigured web URL',
    () async {
      final attempted = <Uri>[];

      final opened = await native_platform.assignLocation(
        null,
        preferredNativeUrl: HealthWebApp.track.preferredNativeUri,
        launcher: (uri) async {
          attempted.add(uri);
          return false;
        },
      );

      expect(opened, isFalse);
      expect(attempted.map((uri) => uri.toString()), ['track://today']);
    },
  );

  test('native fallback rejects a non-HTTPS Track URL', () async {
    final attempted = <Uri>[];

    final opened = await native_platform.assignLocation(
      'http://preview.example.test/track/',
      preferredNativeUrl: HealthWebApp.track.preferredNativeUri,
      launcher: (uri) async {
        attempted.add(uri);
        return false;
      },
    );

    expect(opened, isFalse);
    expect(attempted.map((uri) => uri.toString()), ['track://today']);
  });
}
