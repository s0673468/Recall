import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/background/background_sync_coordinator.dart';
import '../core/background/android_review_upload.dart';
import '../core/background/browser_foreground_sync_coordinator.dart';
import '../core/background/browser_sync_platform.dart';
import '../core/config/recall_config.dart';
import '../core/diagnostics/operational_diagnostics.dart';
import '../core/platform/recall_platform.dart';
import '../features/auth/data/secure_session_storage.dart';
import '../features/reminders/application/study_reminder_controller.dart';
import '../features/reminders/application/recall_reminder_auth.dart';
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
      final studyReminder = StudyReminderController(clock: clock);
      final reminderAuth = recallRunsAsNativeAndroid()
          ? RecallReminderAuth(
              reminder: studyReminder,
              readSession: () {
                try {
                  return Supabase.instance.client.auth.currentSession;
                } catch (_) {
                  return null;
                }
              },
            )
          : null;
      if (reminderAuth != null) {
        startupStage = OperationalCauseCode.startupReminderFailed;
        await studyReminder.invalidateOwner();
      }
      final secureSessionStorage =
          supportsRecallSecureSession(
            isWeb: kIsWeb,
            targetPlatform: defaultTargetPlatform,
          )
          ? SecureRecallSupabaseLocalStorage.forSupabaseUrl(
              config.url,
              readRestorableSession: reminderAuth?.readRestorableSession,
            )
          : null;
      final client = await _client(
        config,
        secureSessionStorage: secureSessionStorage,
        reminderAuth: reminderAuth,
        onStage: (stage) => startupStage = stage,
      );

      final api = RecallApi(
        client,
        clock: clock,
        persistSession: secureSessionStorage?.persistSessionStrict,
        withAuthChange: reminderAuth?.withAuthChange,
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
      if (restoredOwner == null ||
          reminderAuth?.canVerify(restoredOwner.id) != false) {
        await studyReminder.initialize(ownerId: restoredOwner?.id);
      }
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
      Future<void> prepareOwner() async {
        final owner = api.currentUser;
        if (owner == null) return;
        await reminderAuth?.waitForInteractiveAuth();
        if (api.currentUser?.id != owner.id) return;
        if (reminderAuth?.canVerify(owner.id) != false) {
          await studyReminder.recordOwner(owner.id);
        }
        if (api.currentUser?.id != owner.id) return;
        await store.activateOwner(owner.id);
        await prefs.activateOwner(owner.id);
        if (api.currentUser?.id != owner.id) return;
        if (reminderAuth?.canVerify(owner.id) != false) {
          studyReminder.activateOwner(owner.id).ignore();
        }
        unawaited(prefs.syncOwner());
      }

      Future<void> releaseOwner() async {
        try {
          await studyReminder.releaseOwner();
        } finally {
          try {
            await prefs.releaseOwner();
          } finally {
            await store.releaseOwner();
          }
        }
      }

      final controller = ReviewController(
        withDueChange: reminderAuth == null
            ? null
            : studyReminder.withDueChange,
        api: api,
        engine: engine,
        store: store,
        clock: clock,
        prefs: prefs,
        reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
        onReviewEnqueued: scheduleAndroidReviewUpload,
        reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
        beforeSessionLoad: prepareOwner,
        afterSignOut: releaseOwner,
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
    RecallReminderAuth? reminderAuth,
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
        httpClient: reminderAuth == null
            ? null
            : RecallReminderAuthClient(http.Client(), reminderAuth),
        authOptions: FlutterAuthClientOptions(
          localStorage: secureSessionStorage,
          // Recall's Android links open Study. Password sign-in is fenced
          // above; Study links must not also be interpreted as auth callbacks.
          detectSessionInUri: reminderAuth == null,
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
