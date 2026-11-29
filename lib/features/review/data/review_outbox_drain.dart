import 'dart:async';

import '../domain/daily_review_event.dart';
import 'local_review_store.dart';
import 'recall_api.dart';

typedef ReviewDrainReport = ({
  int delivered,
  int remaining,
  Object? sendFailure,
  bool timedOut,
});

/// One durable pass shared by the UI and the Android headless engine. The
/// caller supplies its session and Undo policy; only this pass marks, sends
/// and acknowledges reviews.
class ReviewOutboxDrain {
  final LocalReviewStore store;

  const ReviewOutboxDrain(this.store);

  /// A null result means another engine or controller already owns the drain.
  Future<ReviewDrainReport?> run({
    required String? ownerScope,
    required bool Function() ownsSession,
    required Future<int?> Function(Map<String, dynamic>) applyReview,
    required Duration timeout,
    required DateTime Function() clock,
    required Set<Object> parked,
    required bool Function(Map<String, dynamic>) canSend,
    required bool Function(Map<String, dynamic>) canBatchMark,
    void Function(List<Map<String, dynamic>>)? onPending,
    void Function(Object?)? beforeSend,
    void Function()? reviewsChanged,
    void Function(List<Map<String, dynamic>>)? onReceipts,
  }) => store.withReviewDrain((lease) async {
    if (!ownsSession()) return null;
    final pending = await store.outbox(ownerScope: ownerScope);
    if (pending.isEmpty) {
      parked.clear();
      return (delivered: 0, remaining: 0, sendFailure: null, timedOut: false);
    }
    onPending?.call(pending);
    var timedOut = false;
    // The error of a send that failed in transport or on the server, never a
    // local storage error: only the network's answer says it is unreachable.
    Object? sendFailure;
    // Android's single drainer sends each stable identity once per pass.
    // Preserve the older web delivery path for already-stored duplicates.
    final sentIds = lease.isAndroid ? <Object>{} : null;
    final acknowledged = <Map<String, dynamic>>[];
    final uniqueIds = LocalReviewStore.uniqueDeliveryIds(
      pending,
      legacyReviews: true,
    );
    // Ids already marked attempted by the one batch write; null until the
    // first delivery of this pass proves the transport.
    Set<Object>? batchMarked;
    for (var index = 0; index < pending.length; index++) {
      final entry = pending[index];
      if (!ownsSession()) break;
      // Older reviews retain their original (card, rating time, device) server
      // deduplication path. Malformed or ambiguous identities stay queued.
      final deliveryId = LocalReviewStore.reviewDeliveryId(entry);
      if (!uniqueIds.contains(deliveryId)) break;
      if (parked.contains(deliveryId) ||
          sentIds?.contains(deliveryId) == true) {
        continue;
      }
      final eventId = entry['client_id'];
      if (!canSend(entry)) continue;
      var sending = false;
      Future<int?>? send;
      try {
        // Persist before transport. If Undo already removed it, skip this
        // stale read; otherwise this event remains replayable after any loss.
        if (eventId != null &&
            batchMarked?.contains(eventId) != true &&
            !await store.markReviewAttempted(eventId, ownerScope: ownerScope)) {
          break;
        }
        if (!ownsSession()) break;
        beforeSend?.call(eventId);
        sentIds?.add(deliveryId!);
        // A dead connection can hold a request open for minutes, and Undo,
        // Keep going and sign-out wait for this pass. Stop waiting after the
        // bound: the review stays queued, and apply_review dedupes its replay
        // on client_event_id even if the abandoned request lands later. A
        // legacy review without that id keeps the unbounded wait.
        sending = true;
        send = applyReview(entry);
        await (eventId == null ? send : send.timeout(timeout));
        acknowledged.add(entry);
        if (batchMarked == null && index + 1 < pending.length) {
          if (!ownsSession()) break;
          batchMarked = await _markRemainingAttempted(
            pending.skip(index + 1),
            uniqueIds,
            ownerScope,
            canBatchMark,
          );
        }
      } catch (error) {
        if (RecallApi.isPermanentReviewRejection(error)) {
          // Kept, counted, and retried after a restart; never dropped here.
          parked.add(deliveryId!);
          continue;
        }
        timedOut = error is TimeoutException;
        if (timedOut && send != null) lease.waitForTransport(send);
        if (sending) sendFailure = error;
        break;
      }
    }
    // Delivered reviews changed the server's log and due dates.
    if (acknowledged.isNotEmpty) reviewsChanged?.call();
    // Persist accepted identities before removing their only durable local
    // copy. A failed cache write leaves the idempotent review queued for retry.
    if (acknowledged.isNotEmpty) {
      await store.dailyReviewEvents(
        now: clock(),
        ownerScope: ownerScope,
        requirePersistence: true,
        includePending: false,
        merge: acknowledged
            .map(DailyReviewEvent.fromPending)
            .whereType<DailyReviewEvent>()
            .map((event) => event.receipt),
      );
      if (ownsSession()) onReceipts?.call(acknowledged);
    }
    final remaining = await store.removeAcknowledgedReviews(
      acknowledged,
      ownerScope: ownerScope,
    );
    // Forget ids no longer queued, e.g. delivered by another tab.
    final queuedIds = {
      for (final entry in pending) LocalReviewStore.reviewDeliveryId(entry),
    };
    parked.retainWhere(queuedIds.contains);

    return (
      delivered: acknowledged.length,
      remaining: remaining,
      sendFailure: sendFailure,
      timedOut: timedOut,
    );
  });

  /// Mark the rest of this pass's sendable prefix attempted in one native
  /// write, instead of one whole-outbox rewrite per review. Only an id still
  /// queued comes back; any other id keeps the per-send mark, whose false
  /// result stops the pass. A review this controller can still undo (or that
  /// a rating in flight or a redo of an unconfirmed save can make undoable) is
  /// left out too, so it stays undoable until its own send exactly as before.
  /// A marked review that a later failure leaves unsent is replayed next pass.
  Future<Set<Object>> _markRemainingAttempted(
    Iterable<Map<String, dynamic>> rest,
    Set<Object> uniqueIds,
    String? ownerScope,
    bool Function(Map<String, dynamic>) canBatchMark,
  ) {
    final ids = <Object>[];
    for (final entry in rest) {
      if (!uniqueIds.contains(LocalReviewStore.reviewDeliveryId(entry))) break;
      final id = entry['client_id'];
      if (id != null && canBatchMark(entry)) ids.add(id);
    }
    return store.markReviewsAttempted(ids, ownerScope: ownerScope);
  }
}
