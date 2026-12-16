import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
import '../features/review/application/page_feedback_service.dart';
import '../features/review/application/review_controller.dart';
import '../features/review/data/local_review_store.dart';
import '../features/review/data/page_feedback_api.dart';
import '../features/review/data/recall_api.dart';
import '../features/settings/application/recall_prefs_controller.dart';
import '../features/settings/domain/recall_prefs.dart';

/// Boots Supabase and wires the review feature.
class RecallDependencies {
  final ReviewController reviewController;
  final RecallApi api;
  final PageFeedbackService? pageFeedback;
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
    this.pageFeedback,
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
      if (reminderAuth != null) studyReminder.invalidateOwner().ignore();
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
      void activateReminder(String ownerId) {
        if (api.currentUser?.id != ownerId || !prefs.isActiveOwner(ownerId)) {
          return;
        }
        (reminderAuth?.activateOwner(ownerId) ??
                studyReminder.activateOwner(ownerId))
            .ignore();
      }

      final restoredOwner = api.currentUser;
      startupStage = OperationalCauseCode.startupPreferencesFailed;
      if (restoredOwner == null) {
        studyReminder.releaseOwner().ignore();
        await prefs.releaseOwner();
      } else {
        final ownerId = restoredOwner.id;
        (reminderAuth?.recordOwner(ownerId) ??
                studyReminder.recordOwner(ownerId))
            .ignore();
        // Only the owner-scoped local mirror is on the startup critical path.
        await store.activateOwner(ownerId);
        await prefs.activateOwner(ownerId);
        activateReminder(ownerId);
      }
      startupStage = OperationalCauseCode.startupControllerFailed;
      // The controller subscribes to auth changes in its constructor and loads
      // the queue once there's a session, so it must exist before sign-in.
      Future<void> prepareOwner() async {
        final owner = api.currentUser;
        if (owner == null) return;
        await reminderAuth?.waitForInteractiveAuth();
        if (api.currentUser?.id != owner.id) return;
        (reminderAuth?.recordOwner(owner.id) ??
                studyReminder.recordOwner(owner.id))
            .ignore();
        await store.activateOwner(owner.id);
        await prefs.activateOwner(owner.id);
        if (api.currentUser?.id != owner.id) return;
        activateReminder(owner.id);
        unawaited(prefs.syncOwner());
      }

      Future<void> releaseOwner() async {
        studyReminder.releaseOwner().ignore();
        try {
          await prefs.releaseOwner();
        } finally {
          await store.releaseOwner();
        }
      }

      late final ReviewController controller;
      controller = ReviewController(
        withDueChange: reminderAuth == null
            ? null
            : (change) => studyReminder.withDueChange(
                change,
                readCurrentCount: (ownerId) {
                  if (api.currentUser?.id != ownerId ||
                      !store.isActiveOwner(ownerId)) {
                    return null;
                  }
                  final review = controller.state;
                  return (
                    count: review.globalDueCount,
                    updatedAt: review.globalDueUpdatedAt,
                  );
                },
              ),
        api: api,
        engine: engine,
        store: store,
        clock: clock,
        prefs: prefs,
        reviewSyncDelay: ReviewController.interactiveReviewSyncDelay,
        onReviewEnqueued: scheduleAndroidReviewUpload,
        reviewUndoLimit: ReviewController.interactiveReviewUndoLimit,
        beforeSessionLoad: prepareOwner,
        onTokenRefreshedDuringSetup: reminderAuth == null
            ? null
            : activateReminder,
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

      if (reminderAuth != null) {
        MethodChannelStudyReminderPlatform.setDeliveryVerifier((candidate) {
          final ownerId = api.currentUser?.id;
          if (ownerId == null ||
              !store.isActiveOwner(ownerId) ||
              candidate is! Map) {
            return false;
          }
          // The alarm and the reminder's queued reconciliation can both trail
          // the live review state. Independently check the current snapshot.
          final review = controller.state;
          return candidate['dueCount'] == review.globalDueCount &&
              candidate['dueCountUpdatedAt'] ==
                  review.globalDueUpdatedAt?.millisecondsSinceEpoch &&
              reminderAuth.verifyDelivery(candidate);
        });
      }
      return RecallDependencies(
        reviewController: controller,
        api: api,
        recallPrefs: prefs,
        backgroundSync: backgroundSync,
        studyReminder: studyReminder,
        browserSync: browserSync,
        pageFeedback: recallRunsAsNativeAndroid()
            ? PageFeedbackService(
                api: PageFeedbackApi(client),
                currentOwner: () => api.currentUser?.id,
                owners: api.onAuthStateChange.map(
                  (event) => event.session?.user.id,
                ),
                connectivity: const EventChannel(
                  'com.german.ankiReview/connectivity',
                ).receiveBroadcastStream().cast<bool>(),
              )
            : null,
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
    pageFeedback?.dispose();
    reviewController.dispose();
    recallPrefs.dispose();
    if (recallRunsAsNativeAndroid()) {
      MethodChannelStudyReminderPlatform.setDeliveryVerifier(null);
    }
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
