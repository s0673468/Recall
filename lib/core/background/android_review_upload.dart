import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/data/secure_session_storage.dart';
import '../../features/review/application/review_controller.dart';
import '../../features/review/data/local_review_store.dart';
import '../../features/review/data/recall_api.dart';
import '../../features/review/data/review_outbox_drain.dart';
import '../config/recall_config.dart';
import '../platform/recall_platform.dart';

const androidReviewUploadChannel = MethodChannel(
  'com.german.ankiReview/reviewUpload',
);

void scheduleAndroidReviewUpload() {
  if (!recallRunsAsNativeAndroid()) return;
  // Scheduling is best-effort after the local write. A scheduling failure
  // cannot turn an already durable rating into an unsuccessful gesture.
  unawaited(
    androidReviewUploadChannel
        .invokeMethod<void>('enqueue')
        .catchError((Object _) {}),
  );
}

enum ReviewUploadOutcome { started, drained, partial, failed }

typedef ReviewUploadResult = ({
  ReviewUploadOutcome outcome,
  int count,
  bool retry,
});

/// A headless run uses an access-token-only client. It cannot refresh,
/// sign out, or write a session. Each request checks that the secure session
/// still matches the captured owner and token before using it.
Future<ReviewUploadResult> runAndroidReviewUpload({
  required RecallConfig config,
  required Future<bool> Function() mayReplay,
  Future<String?> Function(String) readSession = readRecallBackgroundSession,
  LocalReviewStore? store,
  http.Client? transport,
  DateTime Function() clock = DateTime.now,
}) async {
  const deferred = (
    outcome: ReviewUploadOutcome.started,
    count: 0,
    retry: true,
  );
  const failed = (outcome: ReviewUploadOutcome.failed, count: 0, retry: true);
  const empty = (outcome: ReviewUploadOutcome.drained, count: 0, retry: false);
  if (!config.isConfigured) return empty;
  SupabaseClient? client;
  http.Client? connection;
  try {
    if (!await mayReplay()) return deferred;
    final saved = await readSession(config.url);
    if (saved == null) return empty;
    final session = Session.fromJson(jsonDecode(saved) as Map<String, dynamic>);
    if (session == null || session.user.id.isEmpty) return failed;
    final local = store ?? LocalReviewStore();
    final scope = LocalReviewStore.reviewScopeForOwner(session.user.id);
    if (session.expiresAt == null || session.isExpired) {
      return (await local.outbox(ownerScope: scope)).isEmpty ? empty : failed;
    }

    final started = Stopwatch()..start();
    final now = clock();
    final correctionCutoff = now.subtract(
      ReviewController.interactiveReviewSyncDelay,
    );
    connection = transport ?? http.Client();
    client = SupabaseClient(
      config.url,
      config.anonKey,
      httpClient: connection,
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      accessToken: () async {
        if (!await mayReplay() || await readSession(config.url) != saved) {
          throw const AuthException('review_upload_session_changed');
        }
        return session.accessToken;
      },
    );
    final api = RecallApi(client, requireReviewRpc: true);
    final heldIds = <Object?>{};
    DateTime? reviewedAt(Map<String, dynamic> entry) {
      final raw = entry['last_review'];
      return raw is String ? DateTime.tryParse(raw) : null;
    }

    final report = await ReviewOutboxDrain(local).run(
      ownerScope: scope,
      ownsSession: () => true,
      applyReview: api.applyReview,
      timeout: const Duration(seconds: 15),
      clock: clock,
      parked: {},
      onPending: (pending) {
        final recent = pending.where(
          (entry) => entry['delivery_attempted'] == false,
        );
        if (recent.any(
          (entry) => reviewedAt(entry)?.isAfter(correctionCutoff) == true,
        )) {
          // The foreground timer restarts on every rating and holds its last
          // few Undo slots together. Preserve that window after it closes.
          heldIds.addAll(
            recent
                .toList()
                .reversed
                .take(ReviewController.interactiveReviewUndoLimit)
                .map((entry) => entry['client_id']),
          );
        }
      },
      canSend: (entry) {
        if (entry['client_id'] == null ||
            started.elapsed >= const Duration(seconds: 45)) {
          return false;
        }
        if (entry['delivery_attempted'] == true) return true;
        final at = reviewedAt(entry);
        return !heldIds.contains(entry['client_id']) &&
            at != null &&
            !at.isAfter(correctionCutoff);
      },
      canBatchMark: (_) => false,
    );
    if (report == null) return deferred;
    if (report.remaining == 0) {
      return (
        outcome: ReviewUploadOutcome.drained,
        count: report.delivered,
        retry: false,
      );
    }
    if (report.delivered > 0) {
      return (
        outcome: ReviewUploadOutcome.partial,
        count: report.delivered,
        retry: true,
      );
    }
    return report.sendFailure == null ? deferred : failed;
  } catch (_) {
    return failed;
  } finally {
    // Close even the send that timed out at the Dart boundary.
    connection?.close();
    try {
      await client?.dispose();
    } catch (_) {
      // Teardown cannot change a result or emit transport details.
    }
  }
}
