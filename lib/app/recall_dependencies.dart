import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/background/background_sync_coordinator.dart';
import '../core/background/android_review_upload.dart';
import '../core/background/browser_foreground_sync_coordinator.dart';
import '../core/background/browser_sync_platform.dart';
import '../core/config/recall_config.dart';
import '../core/diagnostics/operational_diagnostics.dart';
import '../features/auth/data/secure_session_storage.dart';
import '../features/reminders/application/study_reminder_controller.dart';
import '../features/review/application/fsrs_engine.dart';
import '../features/review/application/review_controller.dart';
import '../features/review/data/local_review_store.dart';
import '../features/review/data/recall_api.dart';
import '../features/settings/application/recall_prefs_controller.dart';
import '../features/settings/domain/recall_prefs.dart';

/// Boots Supabase and wires the review feature.
class RecallDependencies {
  final ReviewController reviewController;
  final RecallApi api;
  final RecallPrefsController recallPrefs;
  final BackgroundSyncCoordinator backgroundSync;
  final StudyReminderController studyReminder;
  final BrowserForegroundSyncCoordinator? browserSync;

  const RecallDependencies({
    required this.reviewController,
    required this.api,
    required this.recallPrefs,
    required this.backgroundSync,
    required this.studyReminder,
    this.browserSync,
  });

  static Future<RecallDependencies> create({
    DateTime Function() clock = DateTime.now,
  }) async {
    var startupStage = OperationalCauseCode.startupConfigFailed;
    try {
      final config = await RecallConfig.load();
      if (!config.isConfigured) {
        throw const RecallConfigException();
      }

      startupStage = OperationalCauseCode.startupSupabaseFailed;
      final secureSessionStorage =
          supportsRecallSecureSession(
            isWeb: kIsWeb,
            targetPlatform: defaultTargetPlatform,
          )
          ? SecureRecallSupabaseLocalStorage.forSupabaseUrl(config.url)
          : null;
      final client = await _client(
        config,
        secureSessionStorage: secureSessionStorage,
        onStage: (stage) => startupStage = stage,
      );

      final api = RecallApi(
        client,
        clock: clock,
        persistSession: secureSessionStorage?.persistSessionStrict,
        removePersistedSession:
            secureSessionStorage?.removePersistedSessionStrict,
      );
      final engine = FsrsEngine(
        desiredRetention: RecallPrefs.defaultRetention,
        clock: clock,
      );
      final prefs = RecallPrefsController(api: api);
      final store = LocalReviewStore();
      final restoredOwner = api.currentUser;
      startupStage = OperationalCauseCode.startupReminderFailed;
      final studyReminder = StudyReminderController(clock: clock);
      await studyReminder.initialize(ownerId: restoredOwner?.id);
      startupStage = OperationalCauseCode.startupPreferencesFailed;
      if (restoredOwner == null) {
        await prefs.releaseOwner();
      } else {
        // Only the owner-scoped local mirror is on the startup critical path.
        await store.activateOwner(restoredOwner.id);
        await prefs.activateOwner(restoredOwner.id);
      }
      startupStage = OperationalCauseCode.startupControllerFailed;
      // The controller subscribes to auth changes in its constructor and loads
      // the queue once there's a session, so it must exist before sign-in.
      final controller = ReviewController(
        api: api,
        engine: engine,
        store: store,
        clock: clock,
        prefs: prefs,
        reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
        onReviewEnqueued: scheduleAndroidReviewUpload,
        reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
        beforeSessionLoad: () async {
          final owner = api.currentUser;
          if (owner == null) return;
          // Wait for Android to invalidate the old count before any account
          // setup. A failure in that setup can leave the old alarm generic.
          await studyReminder.recordOwner(owner.id);
          if (api.currentUser?.id != owner.id) return;
          await store.activateOwner(owner.id);
          await prefs.activateOwner(owner.id);
          if (api.currentUser?.id != owner.id) return;
          studyReminder.activateOwner(owner.id).ignore();
          unawaited(prefs.syncOwner());
        },
        afterSignOut: () async {
          try {
            await studyReminder.releaseOwner();
          } finally {
            try {
              await prefs.releaseOwner();
            } finally {
              await store.releaseOwner();
            }
          }
        },
      );
      final backgroundSync = BackgroundSyncCoordinator(
        platform: const MethodChannelBackgroundSyncPlatform(),
        sync: controller.syncPendingInBackground,
      );
      if (restoredOwner != null) unawaited(prefs.syncOwner());
      startupStage = OperationalCauseCode.startupBackgroundFailed;
      await backgroundSync.start();
      final browserSync = BrowserForegroundSyncCoordinator(
        platform: createBrowserSyncPlatform(),
        hasSession: () => controller.currentUser != null,
        syncPending: () => controller.syncPending(preserveUndo: true),
        refreshIfIdle: () => controller.refreshIfIdle(maxAge: Duration.zero),
      )..start();

      return RecallDependencies(
        reviewController: controller,
        api: api,
        recallPrefs: prefs,
        backgroundSync: backgroundSync,
        studyReminder: studyReminder,
        browserSync: browserSync,
      );
    } catch (_) {
      unawaited(
        RecallDiagnostics.instance.record(
          level: OperationalLevel.error,
          component: OperationalComponent.startup,
          operation: OperationalOperation.initializeDependencies,
          outcome: OperationalOutcome.failed,
          causeCode: startupStage,
          retryable: startupStage != OperationalCauseCode.startupConfigFailed,
        ),
      );
      rethrow;
    }
  }

  static Future<SupabaseClient> _client(
    RecallConfig config, {
    SecureRecallSupabaseLocalStorage? secureSessionStorage,
    required void Function(OperationalCauseCode stage) onStage,
  }) async {
    try {
      return Supabase.instance.client;
    } catch (_) {
      if (secureSessionStorage != null) {
        onStage(OperationalCauseCode.startupSecureStorageFailed);
        await secureSessionStorage.initialize();
      }
      onStage(OperationalCauseCode.startupSupabaseFailed);
      await Supabase.initialize(
        url: config.url,
        publishableKey: config.anonKey,
        authOptions: FlutterAuthClientOptions(
          localStorage: secureSessionStorage,
        ),
      );
      return Supabase.instance.client;
    }
  }

  void dispose() {
    browserSync?.dispose();
    reviewController.dispose();
    recallPrefs.dispose();
    studyReminder.dispose();
  }
}

class RecallConfigException implements Exception {
  const RecallConfigException();
  @override
  String toString() =>
      'Supabase config missing — pass SUPABASE_URL and SUPABASE_ANON_KEY '
      'with --dart-define-from-file.';
}
