import 'dart:io';

import 'package:flutter/material.dart';
import 'package:health_anki_flutter/app/recall_app.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/theme/recall_type.dart';

import '../../test/support/recall_acceptance_fixture.dart';

/// The real app and its real storage on invented cards, for proving that an
/// update keeps what is on the phone. Build it from the old and the new source,
/// study a little in the old one, then install the new one over it. The file
/// below, put there by adb, takes the network away.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadRecallFonts();
  final offline = File(
    '/data/data/com.german.health_anki_flutter/files/look-offline',
  ).existsSync();
  runApp(
    RecallApp(
      dependencies: await createSanitizedAcceptanceDependencies(
        scenario: offline
            ? AcceptanceScenario.offline
            : AcceptanceScenario.rich,
        now: DateTime.now().toUtc(),
        resetPreferences: false,
        reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
      ),
    ),
  );
}
