import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../settings/domain/recall_prefs.dart';
import '../domain/stats_models.dart';
import '../domain/study_day.dart';
import '../domain/content_revalidation.dart';
import 'models.dart';
import 'review_replay.dart';

/// Return null if the originating settings session ended during the read.
typedef RecallPrefsMerge =
    Map<String, dynamic>? Function(Map<String, dynamic>? current);

final _reviewAbortSignal = Object();

/// Scope cancellation to this replay, including requests made by legacy
/// fallback. The Supabase client and its other requests stay open.
Future<T> sendReviewBeforeDeadline<T>(
  Future<T> Function() send,
  Duration timeout, {
  required void Function(Future<void>) onAbortUnconfirmed,
}) {
  final abort = Completer<void>();
  final request = runZoned(send, zoneValues: {_reviewAbortSignal: abort});
  return request.timeout(
    timeout,
    onTimeout: () async {
      abort.complete();
      // Wait for the transport's abort acknowledgement. Also bound cleanup if
      // authentication or a transport fails to respond to cancellation.
      final settled = request.then<void>((_) {}, onError: (Object _) {});
      await settled.timeout(
        const Duration(seconds: 1),
        onTimeout: () => onAbortUnconfirmed(settled),
      );
      throw TimeoutException('Review upload timed out', timeout);
    },
  );
}

Future<T> _reviewRequest<T, S, R>(PostgrestBuilder<T, S, R> request) async {
  final abort = Zone.current[_reviewAbortSignal] as Completer<void>?;
  if (abort == null) return await request;
  if (abort.isCompleted) throw http.RequestAbortedException();
  return await request.abortSignal(abort.future);
}

/// All Supabase reads/writes for Recall. RLS scopes rows to the signed-in user.
/// Settings requests also pin their owner across retries and session changes.
///
/// Implements [ReviewReplayGateway] so the multi-device conflict policy in
/// `review_replay.dart` runs against Supabase here and against a modelled
/// server in tests — one algorithm, two transports.
class RecallApi implements ReviewReplayGateway {
  final SupabaseClient client;
  final Future<void> Function(String)? _persistSession;
  final Future<void> Function()? _removePersistedSession;
  final Future<void> Function(Future<void> Function())? _withAuthChange;
  final bool _requireReviewRpc;
  final Duration _prefsRequestTimeout;

  /// Shared instant for queue cutoffs, daily budgets and review history.
  /// `clock` preserves the study zone; the legacy local calendar seams allow
  /// existing date/DST transport tests to explicitly override that zone.
  final DateTime Function() _localNow;
  final bool _useStudyDay;
  final DateTime Function(int year, int month, int day) _localMidnight;

  static const _fsrsSettingsKey = 'fsrs_params';
  static const _recallPrefsKey = 'recall_prefs';

  const RecallApi(
    this.client, {
    Future<void> Function(String)? persistSession,
    Future<void> Function()? removePersistedSession,
    Future<void> Function(Future<void> Function())? withAuthChange,
    bool requireReviewRpc = false,
    Duration prefsRequestTimeout = const Duration(seconds: 10),
    DateTime Function()? clock,
    DateTime Function()? localNow,
    DateTime Function(int year, int month, int day)? localMidnight,
  }) : _persistSession = persistSession,
       _removePersistedSession = removePersistedSession,
       _withAuthChange = withAuthChange,
       _requireReviewRpc = requireReviewRpc,
       _prefsRequestTimeout = prefsRequestTimeout,
       _localNow = clock ?? localNow ?? DateTime.now,
       // Explicit legacy calendar injection is retained for date/DST tests.
       _useStudyDay = localNow == null && localMidnight == null,
       _localMidnight = localMidnight ?? DateTime.new;

  static const _cardSelect =
      'id,guid,stability,difficulty,due,state,reps,lapses,last_review,'
      'cloud_seen,notes!inner(front,back,has_latex,deck_id,latex_svg,tags)';
  static const _duePageSize = 500;
  static const _statsPageSize = 500;
  static const _deckPageSize = 500;
  static const contentRevalidationBatchSize = 20;
  static const _contentRevalidationPageSize = 250;
  static const _contentRevalidationAckPageSize = 1000;
  static const _contentRevalidationScanLimit = 5000;

  String get device =>
      recallDeviceLabel(isWeb: kIsWeb, targetPlatform: defaultTargetPlatform);

  // --- Auth ---
  User? get currentUser => client.auth.currentUser;
  Stream<AuthState> get onAuthStateChange => client.auth.onAuthStateChange;
  Future<void> signIn({required String email, required String password}) {
    final guard = _withAuthChange;
    return guard == null
        ? _signIn(email, password)
        : guard(() => _signIn(email, password));
  }

  Future<void> _signIn(String email, String password) async {
    final response = await client.auth.signInWithPassword(
      email: email,
      password: password,
    );
    final persistSession = _persistSession;
    if (persistSession == null) return;
    final session = response.session ?? client.auth.currentSession;
    if (session == null) {
      await client.auth.signOut();
      await _removePersistedSession?.call();
      throw StateError('Recall sign-in returned no session.');
    }
    try {
      await persistSession(jsonEncode(session.toJson()));
    } catch (_) {
      try {
        await client.auth.signOut();
      } finally {
        await _removePersistedSession?.call();
      }
      rethrow;
    }
  }

  Future<void> signOut() {
    final guard = _withAuthChange;
    return guard == null ? _signOut() : guard(_signOut);
  }

  Future<void> _signOut() async {
    try {
      await client.auth.signOut();
    } catch (_) {
      if (client.auth.currentSession != null) rethrow;
      // GoTrue can report a remote logout failure after it has already cleared
      // the local auth state. Complete that explicit user sign-out rather than
      // reporting a failure while leaving Recall visibly signed out.
      debugPrint(
        'Recall: remote sign-out failed after local session cleared; '
        'completing local sign-out',
      );
    }
    await _removePersistedSession?.call();
  }

  Future<List<DeckRow>> fetchDecks() async {
    final decks = <DeckRow>[];
    int? afterId;
    while (true) {
      var query = client
          .from('decks')
          .select('deck_id,name')
          .eq('deleted', false);
      if (afterId != null) query = query.gt('deck_id', afterId);
      final page = await query
          .order('deck_id', ascending: true)
          .limit(_deckPageSize);
      // A server cap can be lower than our requested page size.
      if (page.isEmpty) break;
      final nextId = (page.last['deck_id'] as num).toInt();
      if (afterId != null && nextId <= afterId) {
        throw StateError('Deck pagination did not advance');
      }
      decks.addAll(page.map((row) => DeckRow.fromMap(row)));
      afterId = nextId;
    }
    // Page by stable identity so a rename/move cannot shift a page boundary.
    // Present the decks A-to-Z, as the previous `.order('name')` query did.
    // Equal names keep a stable order by deck id.
    decks.sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.deckId.compareTo(b.deckId);
    });
    return decks;
  }

  Future<FsrsSettings?> fetchFsrsSettings() async {
    return FsrsSettings.tryParse(await _fetchUserSetting(_fsrsSettingsKey));
  }

  /// Recall's study preferences row (new-card limit, retention, ordering).
  /// Returns null when the row is absent so the caller keeps its defaults.
  Future<Map<String, dynamic>?> fetchRecallPrefs({String? ownerId}) async {
    final owner = ownerId ?? currentUser?.id;
    if (owner == null || currentUser?.id != owner) return null;
    final row = await _readRecallPrefsRow(owner);
    if (currentUser?.id != owner) return null;
    final value = row?['settings_value'];
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  Future<Map<String, dynamic>?> _readRecallPrefsRow(String ownerId) =>
      _prefsRequest(
        client
            .from('user_settings')
            .select('settings_value')
            .eq('user_id', ownerId)
            .eq('settings_key', _recallPrefsKey)
            .maybeSingle(),
      );

  Future<T> _prefsRequest<T, S, R>(PostgrestBuilder<T, S, R> query) {
    final abort = Completer<void>();
    return query
        .abortSignal(abort.future)
        .timeout(
          _prefsRequestTimeout,
          onTimeout: () {
            // The next sync re-reads the row if a write lost its receipt.
            abort.complete();
            throw TimeoutException(
              'Study preferences request timed out',
              _prefsRequestTimeout,
            );
          },
        );
  }

  /// Apply a device's edits to the latest row. The comparison is part of the
  /// write, so a Hub/phone update after our read forces a fresh merge.
  Future<Map<String, dynamic>?> mergeRecallPrefs(
    String ownerId,
    RecallPrefsMerge merge,
  ) async {
    final settings = client.from('user_settings');
    for (var attempt = 0; attempt < 3; attempt++) {
      if (currentUser?.id != ownerId) return null;
      final row = await _readRecallPrefsRow(ownerId);
      if (currentUser?.id != ownerId) return null;
      final previous = row?['settings_value'];
      final next = merge(previous is Map<String, dynamic> ? previous : null);
      if (next == null) return null;

      final PostgrestFilterBuilder<dynamic> write;
      if (row == null) {
        write = settings.upsert(
          {
            'user_id': ownerId,
            'settings_key': _recallPrefsKey,
            'settings_value': next,
          },
          onConflict: 'user_id,settings_key',
          ignoreDuplicates: true,
        );
      } else {
        final update = settings
            .update({'settings_value': next})
            .eq('user_id', ownerId)
            .eq('settings_key', _recallPrefsKey);
        write = previous == null
            ? update.isFilter('settings_value', null)
            : update.eq('settings_value', jsonEncode(previous));
      }
      final receipt = await _prefsRequest(write.select('settings_value'));
      if (receipt.isEmpty) continue;
      if (receipt.length == 1 &&
          receipt.single['settings_value'] is Map<String, dynamic>) {
        return receipt.single['settings_value'] as Map<String, dynamic>;
      }
      throw const FormatException('Invalid study preferences write receipt.');
    }
    throw StateError('Study preferences changed during all three writes.');
  }

  Future<Object?> _fetchUserSetting(String key) async {
    final row = await client
        .from('user_settings')
        .select('settings_value')
        .eq('settings_key', key)
        .maybeSingle();
    return row?['settings_value'];
  }

  /// Study source: due cards and upcoming steps for the wake timer, then up to
  /// [newLimit] new cards ordered per [order]. Optionally restricted to one
  /// deck. `random` shuffles the fetched new-card page with a per-(day, deck)
  /// seed so re-entering the tab mid-day keeps a stable order. Due rows are
  /// paged in the existing 500-row window so a large backlog is never silently
  /// truncated before a presentation-only catch-up sort.
  Future<List<ReviewCard>> fetchQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    int newLimit = 20,
    NewOrder order = NewOrder.oldestFirst,
    Set<int> excludeCardIds = const {},
  }) async {
    final included = deckId == null ? includedDeckIds : null;
    if (included != null && included.isEmpty) return const [];
    RangeError.checkNotNegative(newLimit, 'newLimit');
    // Keep one cutoff and local day even if network reads cross midnight.
    final now = _localNow();
    final revalidationsFuture = _fetchContentRevalidationQueueOrEmpty(
      deckId,
      included,
      excludeCardIds,
    );
    final nowIso = now.toUtc().toIso8601String();

    // Suspended cards (cards.suspended = true, set one-way by the desktop
    // importer) are dormant — never queued as due or new. Filtered server-side
    // so the payload never carries them.
    PostgrestFilterBuilder<List<Map<String, dynamic>>> dueQ = client
        .from('cards')
        .select(_cardSelect)
        .eq('deleted', false)
        .eq('suspended', false)
        .neq('state', 0)
        .lte('due', nowIso);
    PostgrestFilterBuilder<List<Map<String, dynamic>>> newQ = client
        .from('cards')
        .select(_cardSelect)
        .eq('deleted', false)
        .eq('suspended', false)
        .eq('state', 0);

    if (deckId != null) {
      dueQ = dueQ.eq('notes.deck_id', deckId);
      newQ = newQ.eq('notes.deck_id', deckId);
    } else if (included != null) {
      final ids = included.toList()..sort();
      dueQ = dueQ.inFilter('notes.deck_id', ids);
      newQ = newQ.inFilter('notes.deck_id', ids);
    }
    // Cards hidden by an open one-tap flag are excluded before the new-card
    // limit, so a hidden card never uses up the day's introduction budget.
    final excluded = _idList(excludeCardIds);
    if (excluded != null) {
      dueQ = dueQ.not('id', 'in', excluded);
      newQ = newQ.not('id', 'in', excluded);
    }

    // newest_first inverts the id order; random still fetches a stable page
    // (id asc) and shuffles client-side so the same cards recur across loads.
    final newAscending = order != NewOrder.newestFirst;
    // Only the new-card page depends on today's introduction count. Due paging
    // starts alongside that history read instead of waiting behind it, so the
    // queue costs the longer of the two chains rather than their sum.
    // A restart before the step expires needs its due time too. This optional
    // read runs alongside the ordinary queue and never spends new-card slots.
    Future<List<Map<String, dynamic>>> waitingSteps() async {
      try {
        var steps = client
            .from('cards')
            .select(_cardSelect)
            .eq('deleted', false)
            .eq('suspended', false)
            .inFilter('state', [1, 3])
            .gt('due', nowIso);
        if (deckId != null) steps = steps.eq('notes.deck_id', deckId);
        if (included != null) {
          steps = steps.inFilter('notes.deck_id', included.toList()..sort());
        }
        if (excluded != null) steps = steps.not('id', 'in', excluded);
        return await steps.order('due').limit(_duePageSize);
      } catch (_) {
        return const [];
      }
    }

    final results = await Future.wait<List<Map<String, dynamic>>>([
      _fetchAllDueRows(dueQ),
      () async {
        final remainingNewLimit = await _remainingNewSlots(
          newLimit,
          now: now,
          deckId: deckId,
          includedDeckIds: included,
        );
        if (remainingNewLimit == 0) return const <Map<String, dynamic>>[];
        return newQ
            .order('id', ascending: newAscending)
            .limit(remainingNewLimit);
      }(),
      waitingSteps(),
    ]);
    final dueRows = results[0];
    final newRows = results[1];

    var newCards = [
      for (final r in newRows) ReviewCard.fromRow(Map<String, dynamic>.from(r)),
    ];
    if (order == NewOrder.random) {
      newCards = seededShuffle(newCards, newOrderDaySeed(now, deckId));
    }

    final ordinary = [
      for (final r in dueRows) ReviewCard.fromRow(Map<String, dynamic>.from(r)),
      ...newCards,
      for (final row in results[2])
        if ((row['state'] == 1 || row['state'] == 3) &&
            row['due'] != null &&
            DateTime.parse(row['due'] as String).isAfter(now))
          ReviewCard.fromRow(row),
    ];
    // Fetching the priority lane starts before the ordinary queue round-trips,
    // so this adds no serial startup dependency. Deduplicate cards that are
    // both materially revised and ordinarily due.
    final revalidations = await revalidationsFuture;
    final priorityIds = {for (final card in revalidations) card.id};
    return [
      for (final card in revalidations)
        if (!excludeCardIds.contains(card.id)) card,
      for (final card in ordinary)
        if (priorityIds.add(card.id)) card,
    ];
  }

  /// A PostgREST `in` list for [ids], or null when there is nothing to filter.
  static String? _idList(Set<int> ids) {
    if (ids.isEmpty) return null;
    final sorted = ids.toList()..sort();
    return '(${sorted.join(',')})';
  }

  Future<List<ReviewCard>> _fetchContentRevalidationQueueOrEmpty(
    int? deckId,
    Set<int>? includedDeckIds,
    Set<int> excludeCardIds,
  ) async {
    try {
      return await fetchContentRevalidationQueue(
        deckId: deckId,
        includedDeckIds: includedDeckIds,
        excludeCardIds: excludeCardIds,
      );
    } catch (_) {
      // The review-log read is an optional priority lane. Its outage must not
      // take down the ordinary due/new queue.
      debugPrint('Recall: content revalidation unavailable (non-fatal)');
      return const [];
    }
  }

  /// A small priority batch of mature cards whose content changed materially.
  ///
  /// Discovery is deliberately separate from the due/new queries: these cards
  /// may be months from their ordinary due date, and surfacing them must not
  /// change that scheduling state. The append-only review log is the
  /// acknowledgement ledger. Again (rating 1) does not clear a revision;
  /// Hard/Good/Easy after the marker do. Candidate scanning is capped so a
  /// malformed or historic collection cannot turn startup into an unbounded
  /// read.
  Future<List<ReviewCard>> fetchContentRevalidationQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    int limit = contentRevalidationBatchSize,
    Set<int> excludeCardIds = const {},
  }) async {
    final included = deckId == null ? includedDeckIds : null;
    if (included != null && included.isEmpty) return const [];
    final wanted = limit.clamp(0, contentRevalidationBatchSize).toInt();
    if (wanted == 0) return const [];

    final pending = <ReviewCard>[];
    var offset = 0;
    while (offset < _contentRevalidationScanLimit && pending.length < wanted) {
      PostgrestFilterBuilder<List<Map<String, dynamic>>> query = client
          .from('cards')
          .select(_cardSelect)
          .eq('deleted', false)
          .eq('suspended', false)
          .gt('reps', 0)
          .like('notes.tags', '%$contentRevalidationTagPrefix%');
      if (deckId != null) query = query.eq('notes.deck_id', deckId);
      if (included != null) {
        final ids = included.toList()..sort();
        query = query.inFilter('notes.deck_id', ids);
      }
      final rows = await query
          .order('id', ascending: true)
          .range(
            offset,
            (offset + _contentRevalidationPageSize - 1)
                .clamp(0, _contentRevalidationScanLimit - 1)
                .toInt(),
          );
      if (rows.isEmpty) break;
      // A server may cap a response below the requested range. Only an empty
      // page ends discovery; advancing by received rows cannot skip a gap.
      offset += rows.length;

      final candidates = <({ReviewCard card, DateTime revision})>[];
      for (final raw in rows) {
        final card = ReviewCard.fromRow(Map<String, dynamic>.from(raw));
        final revision = contentRevalidationRevision(card.tags);
        // Hidden cards never take a slot in the capped priority batch.
        if (revision != null && !excludeCardIds.contains(card.id)) {
          candidates.add((card: card, revision: revision));
        }
      }
      if (candidates.isNotEmpty) {
        final earliest = candidates
            .map((candidate) => candidate.revision)
            .reduce((a, b) => a.isBefore(b) ? a : b);
        final revisions = {
          for (final candidate in candidates)
            candidate.card.id: candidate.revision,
        };
        final acknowledged = <int>{};
        var logOffset = 0;
        while (acknowledged.length < candidates.length) {
          // review_log is append-only. Its unique ID provides stable paging
          // even when reviews share a timestamp. Do not mistake a server cap
          // for complete acknowledgement history.
          final successfulRows = await client
              .from('review_log')
              .select('card_id,rating,rating_at')
              .inFilter('card_id', revisions.keys.toList())
              .gt('rating', 1)
              .gt('rating_at', earliest.toIso8601String())
              .order('id', ascending: true)
              .range(
                logOffset,
                logOffset + _contentRevalidationAckPageSize - 1,
              );
          if (successfulRows.isEmpty) break;
          logOffset += successfulRows.length;
          for (final row in successfulRows) {
            final cardId = (row['card_id'] as num?)?.toInt();
            final rating = (row['rating'] as num?)?.toInt();
            final ratingAt = DateTime.tryParse(
              row['rating_at'] as String? ?? '',
            );
            final revision = revisions[cardId];
            if (cardId != null &&
                rating != null &&
                isSuccessfulContentRevalidationRating(rating) &&
                ratingAt != null &&
                revision != null &&
                ratingAt.toUtc().isAfter(revision)) {
              acknowledged.add(cardId);
            }
          }
        }
        for (final candidate in candidates) {
          if (!acknowledged.contains(candidate.card.id)) {
            pending.add(candidate.card.asContentRevalidationPending());
            if (pending.length == wanted) break;
          }
        }
      }
    }
    return pending;
  }

  Future<List<Map<String, dynamic>>> _fetchAllDueRows(
    PostgrestFilterBuilder<List<Map<String, dynamic>>> query,
  ) async {
    final rows = <Map<String, dynamic>>[];
    DateTime? afterDue;
    int? afterId;
    while (true) {
      var pageQuery = query;
      if (afterDue != null && afterId != null) {
        final due = afterDue.toUtc().toIso8601String();
        pageQuery = pageQuery.or('due.gt.$due,and(due.eq.$due,id.gt.$afterId)');
      }
      final page = await pageQuery
          .order('due', ascending: true)
          .order('id', ascending: true)
          .limit(_duePageSize);
      // A server-side cap can be lower than our requested limit. Only an
      // empty keyset page proves exhaustion; a short page can still have peers.
      if (page.isEmpty) return rows;
      final last = page.last;
      final nextDue = DateTime.parse(last['due'] as String);
      final nextId = (last['id'] as num).toInt();
      if (afterDue != null &&
          (nextDue.isBefore(afterDue) ||
              (nextDue.isAtSameMomentAs(afterDue) && nextId <= afterId!))) {
        throw StateError('Due-card pagination did not advance');
      }
      rows.addAll(page);
      afterDue = nextDue;
      afterId = nextId;
    }
  }

  /// Only a card first reviewed this study day consumes an introduction slot.
  /// Once the budget is exhausted, later history cannot admit any new cards.
  ///
  /// A card imported from desktop Anki keeps its lifetime `reps` but has no
  /// Recall review_log rows, so its first Recall review is not an
  /// introduction. Every Recall review adds one log row and one rep, so
  /// `reps - Recall log rows` stays the desktop-era rep count; above zero, the
  /// card is not new (the same rule as Health's Recall collector). A card
  /// without earlier log rows has all of its Recall rows today, and today's
  /// read embeds its `reps` in the same statement, so the rule costs no extra
  /// round trip.
  Future<int> _remainingNewSlots(
    int newLimit, {
    required DateTime now,
    int? deckId,
    Set<int>? includedDeckIds,
  }) async {
    final included = deckId == null ? includedDeckIds : null;
    if (newLimit == 0) return 0;
    final localStart = _useStudyDay
        ? StudyDay.start(now)
        : _localMidnight(now.year, now.month, now.day);
    // Production uses the shared Sao Paulo day; calendar-injected tests retain
    // their explicit next-midnight seam for 23/25-hour DST days.
    final localEnd = _useStudyDay
        ? StudyDay.end(now)
        : _localMidnight(now.year, now.month, now.day + 1);
    final startIso = localStart.toUtc().toIso8601String();
    final endIso = localEnd.toUtc().toIso8601String();

    final logSelect = deckId == null && included == null
        ? 'id,card_id'
        : 'id,card_id,cards!inner(notes!inner(deck_id))';
    final todaySelect = deckId == null && included == null
        ? 'id,card_id,state_after,cards(reps)'
        : 'id,card_id,state_after,cards!inner(reps,notes!inner(deck_id))';
    var todayQ = client
        .from('review_log')
        .select(todaySelect)
        .gte('rating_at', startIso)
        .lt('rating_at', endIso);
    if (deckId != null) {
      todayQ = todayQ.eq('cards.notes.deck_id', deckId);
    } else if (included != null) {
      final ids = included.toList()..sort();
      todayQ = todayQ.inFilter('cards.notes.deck_id', ids);
    }
    final todayRows = <int, int>{};
    final repsByCard = <int, int>{};
    // A card whose first Recall review today landed in Learning (state 1)
    // came from the new queue: only new or learning cards land there. This
    // keeps a desktop card reset with Anki's Forget (state 0, reps kept)
    // inside the daily new-card limit.
    final learnedFromNewToday = <int>{};
    final todayCardIds = await _fetchIntroductionCardIds(
      todayQ,
      onRow: (cardId, row) {
        final first = !todayRows.containsKey(cardId);
        todayRows.update(cardId, (count) => count + 1, ifAbsent: () => 1);
        final stateAfter = row['state_after'];
        if (first && stateAfter is num && stateAfter.toInt() == 1) {
          learnedFromNewToday.add(cardId);
        }
        // A card hidden from this account embeds null: no known desktop
        // history, so it counts as an introduction as before.
        final card = row['cards'];
        final reps = card is Map ? card['reps'] : null;
        if (reps is num) repsByCard[cardId] = reps.toInt();
      },
    );
    if (todayCardIds.isEmpty) return newLimit;
    bool hasDesktopHistory(int cardId) =>
        !learnedFromNewToday.contains(cardId) &&
        (repsByCard[cardId] ?? 0) - (todayRows[cardId] ?? 0) > 0;

    // Keep the prior-history URL bounded even after a large review day.
    // A batch of 100 numeric IDs also leaves room for the existing deck filter.
    const priorCardBatchSize = 100;
    final sortedTodayIds = todayCardIds.toList()..sort();
    var remaining = newLimit;
    for (
      var offset = 0;
      offset < sortedTodayIds.length;
      offset += priorCardBatchSize
    ) {
      final batch = sortedTodayIds
          .skip(offset)
          .take(priorCardBatchSize)
          .toList();
      var priorQ = client
          .from('review_log')
          .select(logSelect)
          .inFilter('card_id', batch)
          .lt('rating_at', startIso);
      if (deckId != null) {
        priorQ = priorQ.eq('cards.notes.deck_id', deckId);
      } else if (included != null) {
        final ids = included.toList()..sort();
        priorQ = priorQ.inFilter('cards.notes.deck_id', ids);
      }
      final seenBefore = await _fetchIntroductionCardIds(
        priorQ,
        expectedCardIds: batch.toSet(),
      );
      remaining -= batch
          .where((id) => !seenBefore.contains(id) && !hasDesktopHistory(id))
          .length;
      if (remaining <= 0) return 0;
    }
    return remaining;
  }

  Future<Set<int>> _fetchIntroductionCardIds(
    PostgrestFilterBuilder<List<Map<String, dynamic>>> query, {
    Set<int>? expectedCardIds,
    void Function(int cardId, Map<String, dynamic> row)? onRow,
  }) async {
    final cardIds = <int>{};
    int? afterId;
    while (true) {
      var pageQuery = query;
      if (afterId != null) pageQuery = pageQuery.gt('id', afterId);
      // review_log is append-only; its unique ID is stable even when reviews
      // share a timestamp. A short capped page does not prove exhaustion.
      final page = await pageQuery
          .order('id', ascending: true)
          .limit(_statsPageSize);
      if (page.isEmpty) return cardIds;
      final nextId = (page.last['id'] as num).toInt();
      if (afterId != null && nextId <= afterId) {
        throw StateError('Introduction-history pagination did not advance');
      }
      for (final row in page) {
        if (row['card_id'] != null) {
          final cardId = (row['card_id'] as num).toInt();
          cardIds.add(cardId);
          onRow?.call(cardId, row);
        }
      }
      // Prior history only needs existence for the known batch. Once every
      // card is proven seen, further repeated reviews cannot change the count.
      if (expectedCardIds != null && cardIds.containsAll(expectedCardIds)) {
        return cardIds;
      }
      afterId = nextId;
    }
  }

  /// A bonus batch for "Keep going" after the daily queue is done: cards due
  /// within [horizon] (future learning steps stay on their own clock),
  /// topped up to [limit] with new cards
  /// beyond the day's batch. Returns empty when there is truly nothing more.
  Future<List<ReviewCard>> fetchAheadQueue({
    int? deckId,
    Set<int>? includedDeckIds,
    Duration horizon = const Duration(hours: 24),
    int limit = 20,
    NewOrder order = NewOrder.oldestFirst,
    Set<int> excludeCardIds = const {},
  }) async {
    final included = deckId == null ? includedDeckIds : null;
    if (included != null && included.isEmpty) return const [];
    final now = _localNow();
    final horizonIso = now.toUtc().add(horizon).toIso8601String();

    PostgrestFilterBuilder<List<Map<String, dynamic>>> aheadQ = client
        .from('cards')
        .select(_cardSelect)
        .eq('deleted', false)
        .eq('suspended', false)
        .neq('state', 0)
        .lte('due', horizonIso)
        .or('state.eq.2,due.lte.${now.toUtc().toIso8601String()}');
    if (deckId != null) {
      aheadQ = aheadQ.eq('notes.deck_id', deckId);
    } else if (included != null) {
      final ids = included.toList()..sort();
      aheadQ = aheadQ.inFilter('notes.deck_id', ids);
    }
    final excluded = _idList(excludeCardIds);
    if (excluded != null) aheadQ = aheadQ.not('id', 'in', excluded);
    final aheadRows = await aheadQ.order('due', ascending: true).limit(limit);
    final ahead = [
      for (final r in aheadRows)
        ReviewCard.fromRow(Map<String, dynamic>.from(r)),
    ];

    final newSlots = limit - ahead.length;
    if (newSlots <= 0) return ahead;

    PostgrestFilterBuilder<List<Map<String, dynamic>>> newQ = client
        .from('cards')
        .select(_cardSelect)
        .eq('deleted', false)
        .eq('suspended', false)
        .eq('state', 0);
    if (deckId != null) {
      newQ = newQ.eq('notes.deck_id', deckId);
    } else if (included != null) {
      final ids = included.toList()..sort();
      newQ = newQ.inFilter('notes.deck_id', ids);
    }
    if (excluded != null) newQ = newQ.not('id', 'in', excluded);
    final newAscending = order != NewOrder.newestFirst;
    final newRows = await newQ
        .order('id', ascending: newAscending)
        .limit(newSlots);
    var newCards = [
      for (final r in newRows) ReviewCard.fromRow(Map<String, dynamic>.from(r)),
    ];
    if (order == NewOrder.random) {
      newCards = seededShuffle(newCards, newOrderDaySeed(now, deckId));
    }
    return [...ahead, ...newCards];
  }

  /// A self-contained, JSON-serializable record of one review — what the outbox
  /// stores and replays. Built locally so a review survives an offline session.
  /// [elapsedMs] is the time the card was on screen (front shown → rating
  /// tapped), measured at review time so an offline replay keeps the truth.
  Map<String, dynamic> reviewEntry(
    ReviewCard card,
    ReviewOutcome o, {
    int? elapsedMs,
  }) => {
    'card_id': card.id,
    'guid': card.guid,
    // Local-only metadata survives queue pruning and offline restarts.
    // Replay sends explicit server fields, so these never leave the outbox.
    'deck_id': card.deckId,
    'previous_state': card.state,
    'previous_due': card.due?.toIso8601String(),
    'stability': o.stability,
    'difficulty': o.difficulty,
    'due': o.due.toIso8601String(),
    'state': o.state,
    'reps': o.reps,
    'lapses': o.lapses,
    'last_review': o.reviewedAt.toIso8601String(),
    'rating': o.rating,
    'elapsed_ms': elapsedMs,
    'device': device,
    // Whether this rating cost a lapse, as a *delta*. The absolute `lapses`
    // above is computed off this device's snapshot and is only a fallback for
    // a fresh card; the replay increments the server's counter by this flag so
    // a second device's lapse is never overwritten. See [reviewLapsed].
    'lapsed': o.lapses > card.lapses,
  };

  /// The pre-rating scheduling state of a card, shaped like [reviewEntry], so
  /// an undo can restore the cards row through the same update path a rating
  /// uses (see [undoReview]).
  Map<String, dynamic> restoreEntry(ReviewCard card) => {
    'card_id': card.id,
    'guid': card.guid,
    'stability': card.stability,
    'difficulty': card.difficulty,
    'due': card.due?.toIso8601String(),
    'state': card.state,
    'reps': card.reps,
    'lapses': card.lapses,
    'last_review': card.lastReview?.toIso8601String(),
    'cloud_seen': card.cloudSeen,
  };

  /// Replay one review entry against Supabase: merge the card's FSRS state and
  /// append a log row. Returns the review_log id so a later undo can target
  /// exactly this row.
  ///
  /// Prefers the `apply_review` RPC, which does both writes in one transaction
  /// keyed on `client_event_id` and is therefore genuinely idempotent under the
  /// outbox's at-least-once delivery. Falls back to [_applyReviewClientSide]
  /// when the function isn't deployed.
  Future<int?> applyReview(Map<String, dynamic> e) async {
    final eventId = e['client_id']?.toString();
    if (eventId != null) {
      try {
        return await _applyReviewViaRpc(e, eventId);
      } on PostgrestException catch (error) {
        if (_requireReviewRpc || !_rpcUnavailable(error)) rethrow;
        debugPrint('Recall: apply_review RPC absent; using client-side replay');
      }
    }
    if (_requireReviewRpc) {
      throw const FormatException('missing_client_event_id');
    }
    return _applyReviewClientSide(e);
  }

  /// True when the server definitely refused this exact review and a retry of
  /// the same payload can only fail the same way: an integrity-constraint
  /// violation (SQLSTATE class 23), for example a review whose card was
  /// hard-deleted before a pre-008 `apply_review` logged it. Transport, auth,
  /// RLS and ambiguous-ACK failures are not permanent and stay retryable.
  static bool isPermanentReviewRejection(Object error) {
    if (error is! PostgrestException) return false;
    final code = error.code;
    return code != null && RegExp(r'^23[0-9A-Z]{3}$').hasMatch(code);
  }

  int _requireReviewLogId(Object? value) {
    if (value is int) return value;
    // A successful transport response is not an acknowledgement unless it
    // identifies the durable log row. Keep the outbox queued for a safe retry.
    throw const FormatException('invalid_review_log_id_ack');
  }

  /// One round trip, one transaction. The server anchors idempotency on the
  /// `(card_id, client_event_id)` unique index, so a replay cannot re-count a
  /// review no matter where a previous attempt died — the gap the client-side
  /// path can only narrow, never close (see README, "Replay is not fully
  /// idempotent").
  Future<int?> _applyReviewViaRpc(
    Map<String, dynamic> e,
    String eventId,
  ) async {
    final request = client.rpc<Object?>(
      'apply_review',
      params: {
        'p_card_id': e['card_id'],
        'p_guid': e['guid'],
        'p_rating': e['rating'],
        'p_rating_at': e['last_review'],
        'p_stability': e['stability'],
        'p_difficulty': e['difficulty'],
        'p_due': e['due'],
        'p_state': e['state'],
        'p_lapsed': reviewLapsed(e),
        'p_elapsed_ms': e['elapsed_ms'],
        'p_device': e['device'],
        'p_client_event_id': eventId,
      },
    );
    final id = await _reviewRequest(
      _requireReviewRpc ? request.retry(enabled: false) : request,
    );
    return _requireReviewLogId(id);
  }

  /// PostgREST reports an undeployed function as 404/PGRST202. Anything else is
  /// a real failure and must not be swallowed into the fallback, or a broken
  /// RPC would silently downgrade every device to the weaker path forever.
  bool _rpcUnavailable(PostgrestException error) =>
      error.code == 'PGRST202' || error.code == '404' || error.code == '42883';

  /// Pre-RPC replay: probe the ledger, merge the card, append the log. Three
  /// separate guards, in order:
  ///  1. **Duplicate suppression** — the `client_event_id` ledger short-circuits
  ///     a replay of the *same* review before anything is written.
  ///  2. **Conflict merge** — [applyMergedReview] reconciles this review with
  ///     whatever another device has already written (see `review_replay.dart`).
  ///  3. **Log append** — never re-runs step 2, so a missing ledger column can
  ///     cost us the dedup key without also double-counting the review.
  Future<int?> _applyReviewClientSide(Map<String, dynamic> e) async {
    final eventId = e['client_id']?.toString();
    // Null once we know the ledger column isn't deployed — the whole call then
    // falls back to the legacy (rating_at, device) dedup tuple.
    var ledgerEventId = eventId;
    if (eventId != null) {
      try {
        final existing = await _findLogByEventId(e['card_id'], eventId);
        if (existing != null) return existing;
      } on PostgrestException catch (error) {
        if (!_idempotencySchemaUnavailable(error)) rethrow;
        // Rolling-deploy compatibility only. Once the checked-in migration is
        // applied, every native review takes the server-enforced path above.
        debugPrint(
          'Recall: idempotency schema not deployed; using legacy replay',
        );
        ledgerEventId = null;
      }
    }
    if (ledgerEventId == null) {
      final existing = await _findLogLegacy(e);
      if (existing != null) return existing;
    }

    await applyMergedReview(this, e, memory: _reviewMergeMemory);
    final logId = await _insertReviewLog(e, ledgerEventId);
    _reviewMergeMemory.forget(e);
    return logId;
  }

  /// Merges this API already landed whose log append has not succeeded yet,
  /// so an outbox retry finishes the log without counting the review twice.
  /// Held per instance outside the (const-constructible) object.
  static final _reviewMergeMemories = Expando<ReviewMergeMemory>();
  ReviewMergeMemory get _reviewMergeMemory =>
      _reviewMergeMemories[this] ??= ReviewMergeMemory();

  Future<int?> _findLogByEventId(Object cardId, String eventId) async {
    final existing = await _reviewRequest(
      client
          .from('review_log')
          .select('id')
          .eq('card_id', cardId)
          .eq('client_event_id', eventId)
          .limit(1),
    );
    return existing.isEmpty ? null : _requireReviewLogId(existing.first['id']);
  }

  /// The local outbox is at-least-once: a network response or the on-device
  /// acknowledgement write can fail after Supabase committed the insert.
  /// rating_at is captured at the original tap and survives every replay, so
  /// this stable tuple prevents a retry from creating a second review/log or
  /// regressing a card that has since advanced.
  Future<int?> _findLogLegacy(Map<String, dynamic> e) async {
    final existing = await _reviewRequest(
      client
          .from('review_log')
          .select('id')
          .eq('card_id', e['card_id'])
          .eq('rating_at', e['last_review'])
          .eq('device', e['device'])
          .order('id', ascending: false)
          .limit(1),
    );
    return existing.isEmpty ? null : _requireReviewLogId(existing.first['id']);
  }

  /// Append the log row for an already-merged review. If the ledger column
  /// turns out to be missing at this point the card is already updated, so it
  /// logs without the key rather than replaying the merge and double-counting.
  Future<int?> _insertReviewLog(
    Map<String, dynamic> e,
    String? clientEventId,
  ) async {
    if (clientEventId != null) {
      try {
        final inserted = await _reviewRequest(
          client
              .from('review_log')
              .upsert(
                _reviewLogPayload(e, clientEventId: clientEventId),
                onConflict: 'card_id,client_event_id',
              )
              .select('id')
              .single(),
        );
        return _requireReviewLogId(inserted['id']);
      } on PostgrestException catch (error) {
        if (!_idempotencySchemaUnavailable(error)) rethrow;
        debugPrint('Recall: review logged without its durable event id');
      }
    }
    final inserted = await _reviewRequest(
      client
          .from('review_log')
          .insert(_reviewLogPayload(e))
          .select('id')
          .single(),
    );
    return _requireReviewLogId(inserted['id']);
  }

  @override
  Future<CardSyncState?> readCardState(int cardId) async {
    final row = await _reviewRequest(
      client
          .from('cards')
          .select('reps,lapses,last_review')
          .eq('id', cardId)
          .maybeSingle(),
    );
    return row == null
        ? null
        : CardSyncState.fromRow(Map<String, dynamic>.from(row));
  }

  @override
  Future<int> updateCardWhereReps(
    int cardId, {
    required int? expectedReps,
    required Map<String, dynamic> values,
  }) async {
    final update = client.from('cards').update(values).eq('id', cardId);
    // `reps` doubles as the row version: an applied review always bumps it by
    // one, so requiring the value we read makes the write compare-and-swap.
    // NULL needs `IS NULL` — SQL equality never matches it.
    final guarded = expectedReps == null
        ? update.isFilter('reps', null)
        : update.eq('reps', expectedReps);
    final updated = await _reviewRequest(guarded.select('id'));
    return updated.length;
  }

  Map<String, dynamic> _reviewLogPayload(
    Map<String, dynamic> e, {
    String? clientEventId,
  }) => {
    'card_id': e['card_id'],
    'guid': e['guid'],
    'rating': e['rating'],
    'rating_at': e['last_review'],
    'stability_after': e['stability'],
    'difficulty_after': e['difficulty'],
    'due_after': e['due'],
    'state_after': e['state'],
    'elapsed_ms': e['elapsed_ms'],
    'device': e['device'],
    'client_event_id': ?clientEventId,
  };

  /// Remote Undo needs an atomic server contract. The legacy two-write path
  /// can overwrite another device or leave scheduling and logs inconsistent.
  /// Keep this compatibility entry point fail-closed before any transport.
  static const syncedUndoPolicy = 'never-attempted-local-only-v1';

  Future<void> undoReview(Map<String, dynamic> e) async {
    throw const UndoConflictException();
  }

  /// Insert one queued note flag into `note_flags`. Its durable client event
  /// id is protected by the same server uniqueness contract as reviews.
  /// user_id/status default server-side. Throws if the row can't be inserted
  /// (e.g. the table doesn't exist yet) — the caller keeps the flag queued.
  Future<void> applyFlag(Map<String, dynamic> e) async {
    final eventId = e['client_id']?.toString();
    final payload = <String, dynamic>{
      'card_id': e['card_id'],
      'guid': e['guid'],
      'reason': e['reason'],
      'flagged_at': e['flagged_at'],
      'device': e['device'],
      'client_event_id': ?eventId,
    };
    if (eventId == null) {
      await client.from('note_flags').insert(payload);
      return;
    }
    try {
      await client
          .from('note_flags')
          .upsert(
            payload,
            onConflict: 'card_id,client_event_id',
            ignoreDuplicates: true,
          );
    } on PostgrestException catch (error) {
      if (!_idempotencySchemaUnavailable(error)) rethrow;
      payload.remove('client_event_id');
      await client.from('note_flags').insert(payload);
    }
  }

  /// Open likes are preferences and never part of the hidden-card set.
  Future<List<Map<String, dynamic>>> fetchLikedFlags({int? cardId}) async {
    final flags = <Map<String, dynamic>>[];
    int? afterId;
    while (true) {
      var query = client
          .from('note_flags')
          .select('id,card_id,client_event_id')
          .eq('status', 'open')
          .eq('reason', 'like');
      if (cardId != null) query = query.eq('card_id', cardId);
      if (afterId != null) query = query.gt('id', afterId);
      final page = await query
          .order('id', ascending: true)
          .limit(_statsPageSize);
      if (page.isEmpty) return flags;
      final nextId = (page.last['id'] as num).toInt();
      if (afterId != null && nextId <= afterId) {
        throw StateError('Liked-flag pagination did not advance');
      }
      for (final row in page) {
        if (row['card_id'] is! num || row['client_event_id'] is! String) {
          throw StateError('Liked flag lacks a card or withdrawal identity');
        }
        flags.add({
          'card_id': row['card_id'],
          'client_id': row['client_event_id'],
          'reason': 'like',
        });
      }
      afterId = nextId;
    }
  }

  /// Card ids with an open "don't like" or "delete" flag. Those cards stay out
  /// of the queue until the weekly review resolves or dismisses the flag.
  Future<Set<int>> fetchHiddenCardIds() async => {
    for (final flag in await fetchHiddenFlags()) flag.cardId,
  };

  Future<Set<HiddenFlag>> fetchHiddenFlags() async {
    final hidden = <HiddenFlag>{};
    int? afterId;
    while (true) {
      var query = client
          .from('note_flags')
          .select('id,card_id,client_event_id')
          .eq('status', 'open')
          .inFilter('reason', const ['dislike', 'delete']);
      if (afterId != null) query = query.gt('id', afterId);
      final page = await query
          .order('id', ascending: true)
          .limit(_statsPageSize);
      // A short page may be the server's row cap, not the complete hide set.
      // Use the unique flag ID: several flags can refer to the same card.
      if (page.isEmpty) return hidden;
      final nextId = (page.last['id'] as num).toInt();
      if (afterId != null && nextId <= afterId) {
        throw StateError('Hidden-card pagination did not advance');
      }
      hidden.addAll({
        for (final row in page)
          if (row['card_id'] is num)
            (
              cardId: (row['card_id'] as num).toInt(),
              clientId: row['client_event_id'] as String?,
            ),
      });
      afterId = nextId;
    }
  }

  /// Withdraw a synced one-tap flag the user undid. Only an open flag with
  /// this exact client event id is touched, so a flag the weekly review
  /// already handled keeps its resolution.
  Future<void> dismissFlag({
    required int cardId,
    required String clientEventId,
  }) async {
    await client
        .from('note_flags')
        .update({
          'status': 'dismissed',
          'resolved_at': DateTime.now().toUtc().toIso8601String(),
          'resolution': 'undone in Recall',
        })
        .eq('card_id', cardId)
        .eq('client_event_id', clientEventId)
        .eq('status', 'open');
  }

  bool _idempotencySchemaUnavailable(PostgrestException error) =>
      error.code == '42703' ||
      error.code == '42P10' ||
      error.code == 'PGRST204';

  /// Enriched review-log rows (local timestamp, rating, post-review state and
  /// scheduled due) for the Stats screen's heatmap + retention.
  Future<List<ReviewLogEntry>> fetchReviewLog({int days = 190}) async {
    final since = _localNow()
        .toUtc()
        .subtract(Duration(days: days))
        .toIso8601String();
    final rows = <Map<String, dynamic>>[];
    DateTime? afterRatingAt;
    int? afterId;
    while (true) {
      var query = client
          .from('review_log')
          .select(
            'id,client_event_id,device,card_id,guid,rating_at,rating,state_after,due_after,elapsed_ms',
          )
          .gte('rating_at', since);
      if (afterRatingAt != null && afterId != null) {
        final at = afterRatingAt.toUtc().toIso8601String();
        query = query.or(
          'rating_at.gt.$at,and(rating_at.eq.$at,id.gt.$afterId)',
        );
      }
      final page = await query
          .order('rating_at', ascending: true)
          .order('id', ascending: true)
          .limit(_statsPageSize);
      // A server-side cap can be lower than our requested limit, so only an
      // empty page proves exhaustion (as in the due-card loader).
      if (page.isEmpty) break;
      rows.addAll(page);
      final last = page.last;
      final nextAt = DateTime.parse(last['rating_at'] as String);
      final nextId = (last['id'] as num).toInt();
      if (afterRatingAt != null &&
          (nextAt.isBefore(afterRatingAt) ||
              (nextAt.isAtSameMomentAs(afterRatingAt) && nextId <= afterId!))) {
        throw StateError('Review-log pagination did not advance');
      }
      afterRatingAt = nextAt;
      afterId = nextId;
    }
    return [
      for (final r in rows)
        ReviewLogEntry(
          id: (r['id'] as num).toInt(),
          clientEventId: r['client_event_id'] as String?,
          device: r['device'] as String?,
          cardId: (r['card_id'] as num?)?.toInt(),
          guid: r['guid'] as String?,
          at: DateTime.parse(r['rating_at'] as String).toLocal(),
          rating: (r['rating'] as num).toInt(),
          stateAfter: (r['state_after'] as num?)?.toInt(),
          dueAfter: r['due_after'] == null
              ? null
              : DateTime.parse(r['due_after'] as String).toLocal(),
          elapsedMs: (r['elapsed_ms'] as num?)?.toInt(),
        ),
    ];
  }

  /// note guid -> raw space-delimited `tags` string, for live notes that carry
  /// at least one `node::` tag. Powers the Concepts (node-retention) section:
  /// the service parses `node::<id>` tokens out of each tag string. Only tagged
  /// notes are fetched, so the payload stays small.
  Future<Map<String, String>> fetchNoteTags() async {
    final rows = <Map<String, dynamic>>[];
    String? afterGuid;
    while (true) {
      var query = client
          .from('notes')
          .select('guid,tags')
          .eq('deleted', false)
          .like('tags', '%node::%');
      if (afterGuid != null) query = query.gt('guid', afterGuid);
      final page = await query
          .order('guid', ascending: true)
          .limit(_statsPageSize);
      // A server-side cap can be lower than our requested limit, so only an
      // empty page proves exhaustion (as in the due-card loader).
      if (page.isEmpty) break;
      rows.addAll(page);
      final nextGuid = page.last['guid'] as String;
      // The server orders and filters with its own collation, which may differ
      // from Dart string order. Only an unchanged cursor proves no progress.
      if (nextGuid == afterGuid) {
        throw StateError('Note-tag pagination did not advance');
      }
      afterGuid = nextGuid;
    }
    return {
      for (final r in rows)
        if (r['guid'] != null)
          (r['guid'] as String): (r['tags'] as String?) ?? '',
    };
  }

  /// The METIS concept nodes (id -> title/module) mirrored into the cloud, used
  /// to label the Concepts section. Tolerates an empty table — the section then
  /// falls back to raw node ids (or hides when there is no node data at all).
  Future<List<ConceptNodeInfo>> fetchConceptNodes() async {
    final rows = await client
        .from('concept_nodes')
        .select('node_id,title,module');
    return [
      for (final r in rows)
        ConceptNodeInfo(
          nodeId: r['node_id'] as String,
          title: (r['title'] as String?) ?? r['node_id'] as String,
          module: (r['module'] as String?) ?? '',
        ),
    ];
  }

  /// Read-only concept primers. Propagate failures so the shared cache can
  /// distinguish an unavailable library from a successful empty result.
  ///
  /// `extra_figures` (migration 009) may not be deployed yet: when the full
  /// select fails, the pre-009 select is retried once so primers never
  /// disappear during the rollout; those pages then have no extra figures.
  Future<List<ConceptPage>> fetchConceptPages() async {
    const select =
        'node_id,title,body_html,figure_svg,extra_figures,updated_at';
    const legacySelect = 'node_id,title,body_html,figure_svg,updated_at';
    List<Map<String, dynamic>> rows;
    try {
      rows = await client.from('concept_pages').select(select);
    } on PostgrestException {
      rows = await client.from('concept_pages').select(legacySelect);
    }
    return [
      for (final r in rows)
        ConceptPage(
          nodeId: r['node_id'] as String,
          title: (r['title'] as String?) ?? r['node_id'] as String,
          bodyHtml: (r['body_html'] as String?) ?? '',
          figureSvg: r['figure_svg'] as String?,
          extraFigures: ConceptExtraFigure.parseList(r['extra_figures']),
          updatedAt: DateTime.parse(r['updated_at'] as String),
        ),
    ];
  }

  /// Read the missed cards even when they are no longer due.
  Future<List<ReviewCard>> fetchPracticeCards(Set<int> ids) async {
    final cards = <ReviewCard>[];
    final ordered = ids.toList()..sort();
    for (var i = 0; i < ordered.length; i += 100) {
      final rows = await client
          .from('cards')
          .select(_cardSelect)
          .eq('deleted', false)
          .eq('suspended', false)
          .inFilter('id', ordered.skip(i).take(100).toList());
      cards.addAll(rows.map(ReviewCard.fromRow));
    }
    return cards;
  }

  /// Only the scheduling inputs needed to estimate normal daily reviews.
  Future<List<double>> fetchReviewStabilities({
    required String ownerId,
    required Set<int> includedDeckIds,
    required Set<int> excludeCardIds,
  }) async {
    if (includedDeckIds.isEmpty) return const [];
    final result = <double>[];
    int? cursor;
    while (true) {
      var query = client
          .from('cards')
          .select('id,stability,notes!inner(deck_id)')
          .eq('user_id', ownerId)
          .eq('deleted', false)
          .eq('suspended', false)
          .eq('state', 2)
          .gt('stability', 0)
          .inFilter('notes.deck_id', includedDeckIds.toList()..sort());
      if (cursor != null) query = query.gt('id', cursor);
      final rows = await query.order('id').limit(_statsPageSize);
      if (rows.isEmpty) return result;
      for (final row in rows) {
        final id = (row['id'] as num).toInt();
        if (cursor != null && id <= cursor) {
          throw StateError('Invalid workload page');
        }
        cursor = id;
        if (!excludeCardIds.contains(id)) {
          result.add((row['stability'] as num).toDouble());
        }
      }
    }
  }

  /// Upcoming due dates (local) for scheduled (non-new) cards — powers the due
  /// forecast. Suspended cards are dormant and generate no upcoming workload,
  /// so they're excluded here too. [includedDeckIds] scopes the automatic
  /// forecast; leaving it null preserves unrestricted callers. With ~1.2k
  /// cards a plain ranged select is well within limits.
  Future<List<DateTime>> fetchDueDates({
    Set<int>? includedDeckIds,
    Set<int> excludeCardIds = const {},
  }) async {
    if (includedDeckIds != null && includedDeckIds.isEmpty) return const [];
    final rows = await _fetchDueRows(includedDeckIds: includedDeckIds);
    return [
      for (final r in rows)
        if (r['due'] != null &&
            !excludeCardIds.contains((r['id'] as num?)?.toInt()))
          DateTime.parse(r['due'] as String).toLocal(),
    ];
  }

  /// The same due dates with each card's deck, for the study screen's
  /// catch-up estimate. [stopped] is checked before every page: once it
  /// returns true the read throws instead of paging on.
  Future<List<({int deckId, DateTime due})>> fetchDeckDueDates({
    required Set<int> includedDeckIds,
    Set<int> excludeCardIds = const {},
    bool Function()? stopped,
  }) async {
    if (includedDeckIds.isEmpty) return const [];
    final rows = await _fetchDueRows(
      includedDeckIds: includedDeckIds,
      stopped: stopped,
    );
    return [
      for (final r in rows)
        if (r['due'] != null &&
            !excludeCardIds.contains((r['id'] as num?)?.toInt()))
          (
            deckId: ((r['notes'] as Map)['deck_id'] as num).toInt(),
            due: DateTime.parse(r['due'] as String).toLocal(),
          ),
    ];
  }

  Future<List<Map<String, dynamic>>> _fetchDueRows({
    Set<int>? includedDeckIds,
    bool Function()? stopped,
  }) async {
    final select = includedDeckIds == null
        ? 'id,due'
        : 'id,due,notes!inner(deck_id)';
    final rows = <Map<String, dynamic>>[];
    DateTime? afterDue;
    int? afterId;
    while (true) {
      if (stopped?.call() ?? false) {
        throw StateError('Due-date read stopped');
      }
      var query = client
          .from('cards')
          .select(select)
          .eq('deleted', false)
          .eq('suspended', false)
          .neq('state', 0)
          .not('due', 'is', null);
      if (includedDeckIds != null) {
        final ids = includedDeckIds.toList()..sort();
        query = query.inFilter('notes.deck_id', ids);
      }
      if (afterDue != null && afterId != null) {
        final due = afterDue.toUtc().toIso8601String();
        query = query.or('due.gt.$due,and(due.eq.$due,id.gt.$afterId)');
      }
      final page = await query
          .order('due', ascending: true)
          .order('id', ascending: true)
          .limit(_statsPageSize);
      // A server-side cap can be lower than our requested limit, so only an
      // empty page proves exhaustion (as in the due-card loader).
      if (page.isEmpty) break;
      rows.addAll(page);
      final last = page.last;
      final nextDue = DateTime.parse(last['due'] as String);
      final nextId = (last['id'] as num).toInt();
      if (afterDue != null &&
          (nextDue.isBefore(afterDue) ||
              (nextDue.isAtSameMomentAs(afterDue) && nextId <= afterId!))) {
        throw StateError('Due-date pagination did not advance');
      }
      afterDue = nextDue;
      afterId = nextId;
    }
    return rows;
  }

  /// Per-deck due/new counts via the deck_counts() RPC.
  Future<Map<int, ({int due, int neu})>> fetchDeckCounts() async {
    final counts = <int, ({int due, int neu})>{};
    int? afterId;
    while (true) {
      var query = client.rpc('deck_counts');
      if (afterId != null) query = query.gt('deck_id', afterId);
      final res = await query
          .order('deck_id', ascending: true)
          .limit(_deckPageSize);
      final rows = (res as List).cast<Map<String, dynamic>>();
      if (rows.isEmpty) return counts;
      final nextId = (rows.last['deck_id'] as num).toInt();
      if (afterId != null && nextId <= afterId) {
        throw StateError('Deck-count pagination did not advance');
      }
      for (final r in rows) {
        counts[(r['deck_id'] as num).toInt()] = (
          due: (r['due'] as num?)?.toInt() ?? 0,
          neu: (r['new'] as num?)?.toInt() ?? 0,
        );
      }
      afterId = nextId;
    }
  }
}

String recallDeviceLabel({
  required bool isWeb,
  required TargetPlatform targetPlatform,
}) {
  if (isWeb) return 'web';
  return switch (targetPlatform) {
    TargetPlatform.iOS => 'ios',
    TargetPlatform.android => 'android',
    _ => 'desktop',
  };
}

/// Synced or attempted reviews require an atomic server Undo contract.
class UndoConflictException implements Exception {
  const UndoConflictException();

  @override
  String toString() => 'Synced reviews cannot be undone';
}
