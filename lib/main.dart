import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/recall_app.dart';
import 'core/background/android_reminder_proof.dart';
import 'core/background/android_review_upload.dart';
import 'core/config/recall_config.dart';
import 'core/diagnostics/operational_diagnostics.dart';
import 'core/diagnostics/operational_diagnostics_export.dart';
import 'core/diagnostics/recall_error_handlers.dart';
import 'theme/recall_theme.dart';
import 'theme/recall_type.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(recallSystemBars);

  // Nothing here waits for anything else, so a cold start waits only once.
  final (diagnostics, _, _) = await (
    OperationalDiagnostics.create(
      exporter: const MethodChannelOperationalEventExporter(),
    ),
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
    loadRecallFonts(),
  ).wait;
  RecallDiagnostics.install(diagnostics);
  installRecallErrorHandlers(diagnostics);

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
