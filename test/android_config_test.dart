import 'dart:io';

import 'package:flutter/material.dart' show Colors;
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml');
  final appBuild = File('android/app/build.gradle.kts');
  final androidSettings = File('android/settings.gradle.kts');
  final gradleProperties = File('android/gradle.properties');
  final wrapperProperties = File(
    'android/gradle/wrapper/gradle-wrapper.properties',
  );
  final setupFlutter = File('.github/actions/setup-flutter/action.yml');
  final flutterVersion = File('.flutter-version');
  final flutterMetadata = File('.metadata');
  final pubspecLock = File('pubspec.lock');
  final androidSetup = File('ANDROID_SETUP.md');
  final mainActivity = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'MainActivity.kt',
  );
  final reminderReceiver = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'RecallReminderReceiver.kt',
  );
  final reminderWrites = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'RecallReminderWrites.kt',
  );
  final widgetProvider = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'RecallWidgetProvider.kt',
  );
  final contracts = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'RecallContracts.kt',
  );
  final diagnostics = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'RecallOperationalDiagnostics.kt',
  );
  final notificationReadiness = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'RecallReminderNotifications.kt',
  );
  final networkTransition = File(
    'android/app/src/main/kotlin/com/german/health_anki_flutter/'
    'ValidatedNetworkTransition.kt',
  );
  final strings = File('android/app/src/main/res/values/strings.xml');
  final shortcuts = File('android/app/src/main/res/xml/shortcuts.xml');
  final widgetInfo = File(
    'android/app/src/main/res/xml/recall_widget_info.xml',
  );
  final dartMain = File('lib/main.dart');
  final pubspec = File('pubspec.yaml');
  final historicalSigningExample = File(
    'android/key.properties.historical.example',
  );

  test('Android version advances the previously distributed build', () {
    final match = RegExp(
      r'^version:\s*[^+\s]+\+(\d+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync());

    expect(match, isNotNull, reason: 'pubspec must declare a build number');
    expect(
      int.parse(match!.group(1)!),
      greaterThan(2004),
      reason: 'Android build 2004 is installed and must update in place',
    );
  });

  test('Android host preserves the historical Recall application identity', () {
    expect(
      manifest.existsSync(),
      isTrue,
      reason: 'Android manifest is required',
    );
    expect(
      appBuild.existsSync(),
      isTrue,
      reason: 'Android app build is required',
    );
    expect(
      mainActivity.existsSync(),
      isTrue,
      reason: 'MainActivity is required',
    );

    final build = appBuild.readAsStringSync();
    expect(build, contains('namespace = "com.german.health_anki_flutter"'));
    expect(build, contains('applicationId = "com.german.health_anki_flutter"'));
    expect(build, contains('compileSdk = 37'));
    expect(build, contains('targetSdk = flutter.targetSdkVersion'));
    expect(build, contains('minSdk = 24'));
  });

  test(
    'Android 17 toolchain stays explicit on the supported stable matrix',
    () {
      final build = appBuild.readAsStringSync();
      final settings = androidSettings.readAsStringSync();
      final gradle = gradleProperties.readAsStringSync();
      final wrapper = wrapperProperties.readAsStringSync();
      final flutterSetup = setupFlutter.readAsStringSync();
      final setupGuide = androidSetup.readAsStringSync();

      expect(build, contains('compileSdk = 37'));
      expect(build, contains('targetSdk = flutter.targetSdkVersion'));
      expect(settings, contains('com.android.application") version "9.2.1"'));
      expect(
        settings,
        contains('org.jetbrains.kotlin.android") version "2.4.0"'),
      );
      expect(gradle, contains('android.builtInKotlin=false'));
      expect(gradle, contains('android.newDsl=false'));
      expect(wrapper, contains('gradle-9.4.1-all.zip'));
      expect(wrapper, contains('distributionSha256Sum='));
      expect(flutterVersion.readAsStringSync().trim(), '3.47.1');
      expect(flutterSetup, contains('.flutter-version'));
      expect(flutterSetup, contains('./tool/flutterw --version'));
      expect(
        flutterMetadata.readAsStringSync(),
        contains('6655482ec06e547f90abf8ae7590466f4415978d'),
      );
      expect(setupGuide, contains('target SDK 36'));
      expect(setupGuide, contains('declared in `.flutter-version`'));
      expect(setupGuide, contains('compile SDK: 37'));
    },
  );

  test(
    'Android keeps local network and unused native passkey surfaces blocked',
    () {
      final xml = manifest.readAsStringSync();
      final lock = pubspecLock.readAsStringSync();
      final directDependencies = pubspec.readAsStringSync();
      final activity = mainActivity.readAsStringSync();

      expect(xml, isNot(contains('android.permission.ACCESS_LOCAL_NETWORK')));
      expect(directDependencies, contains('supabase_flutter: ^2.17.2'));
      expect(directDependencies, contains('flutter_secure_storage: ^11.0.0'));
      for (final removedPackage in [
        'device_info_plus',
        'package_info_plus',
        'passkeys',
        'passkeys_android',
        'ua_client_hints',
      ]) {
        expect(
          RegExp('^  $removedPackage:', multiLine: true).hasMatch(lock),
          isFalse,
          reason: '$removedPackage must not restore an unused Android surface.',
        );
      }
      for (final removedRegistration in [
        'DeviceInfoPlusPlugin',
        'PackageInfoPlugin',
        'UAClientHintsPlugin',
      ]) {
        expect(activity, isNot(contains(removedRegistration)));
      }
    },
  );

  test('Android release signing is explicit and continuity-safe', () {
    final build = appBuild.readAsStringSync();

    expect(
      build,
      contains('signingMode == "historicalContinuity"'),
      reason: 'The installed Pixel signer needs one explicit continuity path.',
    );
    expect(build, contains('Recall/signing/recall-historical.keystore'));
    expect(build, isNot(contains('allowDebugReleaseSigning')));
    expect(build, contains('Release signing requires android/key.properties'));
    expect(historicalSigningExample.existsSync(), isTrue);
    expect(
      historicalSigningExample.readAsStringSync().trim(),
      'signingMode=historicalContinuity',
    );
  });

  test('Android manifest is private, edge-to-edge, and deep-link aware', () {
    final xml = manifest.readAsStringSync();

    expect(xml, contains('android:label="@string/app_name"'));
    expect(
      strings.readAsStringSync(),
      contains('<string name="app_name">Recall</string>'),
    );
    expect(xml, contains('android:allowBackup="false"'));
    expect(xml, contains('android:usesCleartextTraffic="false"'));
    expect(xml, contains('android:enableOnBackInvokedCallback="true"'));
    expect(xml, contains('android.permission.INTERNET'));
    expect(xml, contains('android.permission.ACCESS_NETWORK_STATE'));
    expect(xml, contains('android.permission.POST_NOTIFICATIONS'));
    expect(xml, contains('android.permission.RECEIVE_BOOT_COMPLETED'));
    expect(xml, contains('android:scheme="recall"'));
    expect(xml, contains('android:host="study"'));
    expect(
      RegExp(
        r'android\.permission\.USE_BIOMETRIC"\s+tools:node="remove"',
      ).hasMatch(xml),
      isTrue,
    );
    expect(
      RegExp(
        r'android\.permission\.USE_CREDENTIALS"\s+tools:node="remove"',
      ).hasMatch(xml),
      isTrue,
    );
    expect(
      RegExp(
        r'android\.permission\.CREDENTIAL_MANAGER_SET_ORIGIN"\s+'
        r'tools:node="remove"',
      ).hasMatch(xml),
      isTrue,
    );
    expect(xml, isNot(contains('android.permission.SCHEDULE_EXACT_ALARM')));

    final bootstrap = dartMain.readAsStringSync();
    expect(bootstrap, contains('SystemUiMode.edgeToEdge'));
    // The value itself, so it holds wherever the constant is written.
    expect(bootstrap, contains('setSystemUIOverlayStyle(houseSystemBars)'));
    expect(houseSystemBars.statusBarColor, Colors.transparent);
    expect(houseSystemBars.systemNavigationBarColor, Colors.transparent);
  });

  test('Android native bridges expose only the maintained Recall channels', () {
    final kotlin = [
      mainActivity.readAsStringSync(),
      contracts.readAsStringSync(),
      diagnostics.readAsStringSync(),
      notificationReadiness.readAsStringSync(),
      networkTransition.readAsStringSync(),
    ].join('\n');

    expect(kotlin, contains('com.german.ankiReview/studyReminder'));
    expect(kotlin, contains('com.german.ankiReview/widget'));
    expect(kotlin, contains('com.german.ankiReview/operationalDiagnostics'));
    expect(kotlin, contains('requestPermission'));
    expect(kotlin, contains('openSettings'));
    expect(kotlin, contains('areNotificationsEnabled'));
    expect(kotlin, contains('NEEDS_RUNTIME_PERMISSION'));
    expect(kotlin, contains('onCapabilitiesChanged'));
    expect(kotlin, contains('NET_CAPABILITY_VALIDATED'));
    expect(kotlin, contains('updatedAtEpochMs'));
    expect(kotlin, contains('operational-event/v2'));
  });

  test('Android preserves every maintained integration channel', () {
    final mainActivitySource = mainActivity.readAsStringSync();
    final contractsSource = contracts.readAsStringSync();
    for (final channel in [
      'com.german.ankiReview/backgroundSync',
      'com.german.ankiReview/operationalDiagnostics',
      'com.german.ankiReview/studyReminder',
      'com.german.ankiReview/widget',
    ]) {
      expect(
        contractsSource,
        contains(channel),
        reason: 'Android must declare the maintained integration $channel',
      );
    }

    String section(String start, String end) {
      final startIndex = mainActivitySource.indexOf(start);
      final endIndex = mainActivitySource.indexOf(
        end,
        startIndex + start.length,
      );
      expect(
        startIndex,
        isNonNegative,
        reason: 'Missing Android block: $start',
      );
      expect(
        endIndex,
        greaterThan(startIndex),
        reason: 'Missing block end: $end',
      );
      return mainActivitySource.substring(startIndex, endIndex);
    }

    final studyReminderBlock = section(
      'MethodChannel(messenger, RecallContracts.studyReminderChannel)',
      'MethodChannel(messenger, RecallContracts.widgetChannel)',
    );
    for (final handler in [
      '"requestPermission" -> requestNotificationPermission(result)',
      'RecallReminderWrites.handle(applicationContext, call, result)',
    ]) {
      expect(studyReminderBlock, contains(handler));
    }
    final reminderWritesSource = reminderWrites.readAsStringSync();
    for (final method in ['setOwner', 'invalidateCount', 'apply', 'cancel']) {
      expect(reminderWritesSource, contains('"$method" ->'));
    }

    final widgetBlock = section(
      'MethodChannel(messenger, RecallContracts.widgetChannel)',
      'MethodChannel(messenger, RecallContracts.operationalDiagnosticsChannel)',
    );
    for (final handler in ['"update" ->', '"clear" ->']) {
      expect(widgetBlock, contains(handler));
    }

    final diagnosticsBlock = section(
      'MethodChannel(messenger, RecallContracts.operationalDiagnosticsChannel)',
      'backgroundSyncChannel = MethodChannel(',
    );
    expect(diagnosticsBlock, contains('call.method != "mirror"'));
    expect(
      diagnosticsBlock,
      contains(
        'RecallOperationalDiagnostics.write(applicationContext, payload)',
      ),
    );

    // The opening waits for the launch screen through the family's own plugin.
    // Android keeps only one listener, so a second one here would silence it.
    expect(
      mainActivitySource,
      contains('plugins.add(house.style.HouseStylePlugin())'),
    );
    expect(mainActivitySource, isNot(contains('setOnExitAnimationListener')));
    // A start from a reminder or the widget has no opening to wait for, and the
    // launch picture would flash over the page.
    expect(
      mainActivitySource,
      contains(
        'intent?.action != Intent.ACTION_MAIN) {\n'
        '            splashScreen.clearOnExitAnimationListener()',
      ),
    );

    final backgroundRegistrationBlock = section(
      'backgroundSyncChannel = MethodChannel('
          'messenger, RecallContracts.backgroundSyncChannel)',
      'private fun registerMaintainedPlugins(',
    );
    expect(backgroundRegistrationBlock, contains('call.method == "ready"'));
    expect(backgroundRegistrationBlock, contains('registerReconnectSync()'));

    final reconnectCallbackBlock = section(
      'private fun requestBackgroundSync()',
      'private fun finishBackgroundSync()',
    );
    expect(reconnectCallbackBlock, contains('backgroundSyncChannel ?:'));
    expect(
      reconnectCallbackBlock,
      contains('channel.invokeMethod("performSync"'),
    );
    expect(
      mainActivitySource,
      contains('validatedNetwork.onCapabilitiesChanged'),
    );
  });

  test('Android reminder and widget remain aggregate-only', () {
    expect(reminderReceiver.existsSync(), isTrue);
    expect(widgetProvider.existsSync(), isTrue);
    expect(shortcuts.existsSync(), isTrue);
    expect(widgetInfo.existsSync(), isTrue);

    final nativeSources = [
      reminderReceiver.readAsStringSync(),
      widgetProvider.readAsStringSync(),
      mainActivity.readAsStringSync(),
      contracts.readAsStringSync(),
      diagnostics.readAsStringSync(),
    ].join('\n');
    expect(nativeSources, contains('recall://study'));
    expect(nativeSources, contains('due_count'));
    for (final forbidden in [
      'SUPABASE_URL',
      'SUPABASE_ANON_KEY',
      'review_log',
      'card_id',
      'user_id',
    ]) {
      expect(nativeSources, isNot(contains(forbidden)));
    }
    expect(
      nativeSources,
      isNot(matches(RegExp(r'''["'](?:front|back)["']'''))),
    );
  });

  // Reminder recurrence, durable deduplication and blocked delivery are exercised
  // against Android preferences/alarms in RecallReminderRecurrenceTest.

  test('Android notification settings launch is versioned and guarded', () {
    final notifications = notificationReadiness.readAsStringSync();
    final activity = mainActivity.readAsStringSync();

    expect(
      notifications,
      contains('Settings.ACTION_APP_NOTIFICATION_SETTINGS'),
    );
    expect(
      notifications,
      contains('Settings.ACTION_APPLICATION_DETAILS_SETTINGS'),
    );
    expect(notifications, contains('Uri.fromParts("package"'));
    expect(notifications, contains('resolveActivity(context.packageManager)'));
    expect(notifications, contains('catch (_: ActivityNotFoundException)'));
    expect(notifications, contains('catch (_: SecurityException)'));
    expect(
      activity,
      contains('RecallReminderNotifications.openSettings(this)'),
    );
  });

  test('Android widget uses one private immutable stale-deadline refresh', () {
    final provider = widgetProvider.readAsStringSync();
    final info = widgetInfo.readAsStringSync();

    expect(provider, contains('ACTION_REFRESH_STALE'));
    expect(provider, contains('updatedAtEpochMs + staleAfterMs'));
    expect(provider, contains('AlarmManager.RTC'));
    expect(provider, contains('manager.set('));
    expect(provider, isNot(contains('setAndAllowWhileIdle')));
    expect(provider, contains('PendingIntent.FLAG_IMMUTABLE'));
    expect(provider, contains('manager.cancel(staleRefreshIntent(context))'));
    expect(provider, contains('if (intent.action == ACTION_REFRESH_STALE)'));
    expect(provider, contains('updateAll(context)'));
    expect(info, contains('android:updatePeriodMillis="0"'));
  });
}
