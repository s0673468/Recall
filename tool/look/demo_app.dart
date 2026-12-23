import 'package:flutter/material.dart';
import 'package:health_anki_flutter/app/recall_app.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/theme/recall_type.dart';

import '../../test/support/recall_acceptance_fixture.dart';
import 'demo_content.dart';

/// The real app on the invented library, for judging movement on an emulator:
/// flutter build apk --profile --target tool/look/demo_app.dart
/// Nothing here reaches a server, and nothing is kept after it closes.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadRecallFonts();
  final now = DateTime.now().toUtc();
  runRecall(
    () => createSanitizedAcceptanceDependencies(
      scenario: AcceptanceScenario.rich,
      now: now,
      reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
      reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
      library: demoLibrary(now: now, due: 40),
    ),
  );
}
