import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/recall_app.dart';
import 'core/background/android_reminder_proof.dart';
import 'core/background/android_review_upload.dart';
import 'core/config/recall_config.dart';
import 'core/diagnostics/operational_diagnostics.dart';
import 'core/diagnostics/operational_diagnostics_export.dart';
import 'core/diagnostics/recall_error_handlers.dart';
import 'theme/recall_look.dart';
import 'theme/recall_type.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  final diagnostics = await OperationalDiagnostics.create(
    exporter: const MethodChannelOperationalEventExporter(),
  );
  RecallDiagnostics.install(diagnostics);
  installRecallErrorHandlers(diagnostics);

  await Future.wait([loadRecallFonts(), RecallLook.load()]);

  runApp(const RecallBootstrapApp());
}

/// WorkManager starts this entrypoint in a headless Android Flutter engine.
@pragma('vm:entry-point')
Future<void> recallReviewUploadMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final result = await runAndroidReviewUpload(
    config: await RecallConfig.load(),
    mayReplay: () async =>
        await androidReviewUploadChannel.invokeMethod<bool>('mayReplay') ==
        true,
  );
  await androidReviewUploadChannel.invokeMethod<void>('complete', {
    'outcome': result.outcome.name,
    'count': result.count.clamp(0, 1000),
  });
}

@pragma('vm:entry-point')
Future<void> recallReminderProofMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final candidate = await androidReminderProofChannel.invokeMethod<Object?>(
    'candidate',
  );
  final approved = await verifyAndroidReminderInBackground(
    config: await RecallConfig.load(),
    candidate: candidate,
  );
  await androidReminderProofChannel.invokeMethod<void>('complete', approved);
}
