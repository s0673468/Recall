import 'dart:async';

import '../domain/study_day.dart';
import 'local_review_store.dart';
import 'recall_api.dart';

/// Prefer fresh server counts online, overlaying only certainly unsent reviews.
/// Offline reads use the last accepted baseline and its local review coverage,
/// only within the São Paulo study day it was fetched in: a baseline from
/// another day (before the new-card reset and overnight due cards) is treated
/// as missing (unknown) rather than shown as today's counts.
class OfflineDeckCounts {
  OfflineDeckCounts({
    required this.api,
    required this.store,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final RecallApi api;
  final LocalReviewStore store;
  final DateTime Function() clock;
  int _request = 0;

  Future<Map<int, ({int due, int neu})>> load({required bool offline}) async {
    final request = ++_request;
    final ownerScope = store.activeOwnerScope;
    bool current() =>
        request == _request && ownerScope == store.activeOwnerScope;
    if (!offline) {
      final boundaryFuture = store.deckCountsRefreshBoundary(
        ownerScope: ownerScope,
      );
      final response = api.fetchDeckCounts();
      // A concurrent mutation can invalidate the boundary; still consume errors.
      unawaited(response.then<void>((_) {}, onError: (Object _) {}));
      final boundary = await boundaryFuture;
      if (!current()) throw StateError('Deck count request expired');
      try {
        final fetchedAt = clock().toUtc();
        final counts = await response;
        if (!current()) throw StateError('Deck count request expired');
        if (boundary != null) {
          final accepted = await store.saveDeckCounts(
            counts,
            fetchedAt: fetchedAt,
            ownerScope: ownerScope,
            canWrite: current,
            boundary: boundary,
          );
          if (!current()) throw StateError('Deck count request expired');
          if (accepted != null) return accepted;
        }
        // Prefer local reconciliation if a review crossed this fetch, but a
        // missing/legacy cache must never make a successful online read fail.
        final snapshot = _today(
          await store.loadDeckCounts(ownerScope: ownerScope),
        );
        if (!current()) throw StateError('Deck count request expired');
        return snapshot?.counts ?? counts;
      } catch (_) {
        if (!current()) rethrow;
        final snapshot = _today(
          await store.loadDeckCounts(ownerScope: ownerScope),
        );
        if (!current()) throw StateError('Deck count request expired');
        if (snapshot == null) rethrow;
        return snapshot.counts;
      }
    }
    final snapshot = _today(await store.loadDeckCounts(ownerScope: ownerScope));
    if (!current()) throw StateError('Deck count request expired');
    if (snapshot == null) throw StateError('Deck counts unavailable offline');
    return snapshot.counts;
  }

  ({Map<int, ({int due, int neu})> counts, DateTime fetchedAt})? _today(
    ({Map<int, ({int due, int neu})> counts, DateTime fetchedAt})? snapshot,
  ) => snapshot == null || !StudyDay.contains(snapshot.fetchedAt, clock())
      ? null
      : snapshot;
}
