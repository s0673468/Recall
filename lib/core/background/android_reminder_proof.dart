import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/data/secure_session_storage.dart';
import '../../features/reminders/application/recall_reminder_auth.dart';
import '../../features/reminders/application/study_reminder_controller.dart';
import '../../features/review/data/local_review_store.dart';
import '../config/recall_config.dart';

const androidReminderProofChannel = MethodChannel(
  'com.german.ankiReview/reminderProof',
);

/// This check never contacts Supabase or restores the session into an SDK.
Future<bool> verifyAndroidReminderInBackground({
  required RecallConfig config,
  required Object? candidate,
  Future<String?> Function(String) readSession = readRecallBackgroundSession,
  DateTime Function() clock = DateTime.now,
}) async {
  if (!config.isConfigured || candidate is! Map) return false;
  try {
    final saved = await readSession(config.url);
    if (saved == null) return false;
    final session = Session.fromJson(jsonDecode(saved) as Map<String, dynamic>);
    if (session == null ||
        session.user.id.isEmpty ||
        candidate['ownerKey'] != reminderSessionKey(session)) {
      return false;
    }
    final now = clock();
    final expiresAt = session.expiresAt;
    // A refreshable saved session still identifies the local account after
    // its access token expires. This proof never uses either token over HTTP.
    if (expiresAt == null ||
        (expiresAt <= now.millisecondsSinceEpoch ~/ 1000 &&
            session.refreshToken?.isNotEmpty != true)) {
      return false;
    }
    final local = LocalReviewStore();
    final ownerId = session.user.id;
    final snapshot = await local.latestReminderSnapshot(ownerId);
    final count = snapshot?.count;
    final updatedAt = snapshot?.updatedAt;
    if (count == null ||
        count < 0 ||
        updatedAt == null ||
        !isReminderDueCountFresh(
          count: count,
          updatedAt: updatedAt,
          now: now,
        ) ||
        candidate['dueCount'] != count ||
        candidate['dueCountUpdatedAt'] != updatedAt.millisecondsSinceEpoch) {
      return false;
    }
    final scope = LocalReviewStore.reviewScopeForOwner(ownerId);
    final activity = await local.dailyReviewEvents(now: now, ownerScope: scope);
    return activity.isEmpty &&
        (await local.flagOutbox(ownerScope: scope)).isEmpty &&
        await readSession(config.url) == saved;
  } catch (_) {
    return false;
  }
}
