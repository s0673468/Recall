import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:supabase_flutter/supabase_flutter.dart'
    show
        AuthApiException,
        AuthChangeEvent,
        AuthException,
        AuthRetryableFetchException,
        AuthState,
        PostgrestException,
        User;

import '../../../core/background/background_sync_coordinator.dart';
import '../../../core/diagnostics/operational_diagnostics.dart';
import '../../settings/application/recall_prefs_controller.dart';
import '../../settings/domain/recall_prefs.dart';
import '../data/catch_up_state.dart';
import '../data/local_review_preferences.dart';
import '../data/local_review_lock.dart';
import '../data/local_review_store.dart';
import '../data/models.dart';
import '../data/recall_api.dart';
import '../data/recall_read_cache.dart';
import '../domain/concept_attribution.dart';
import '../domain/stats_models.dart';
import '../domain/study_day.dart';
import '../domain/study_pace.dart';
import '../domain/daily_review_event.dart';
import 'backlog_catch_up.dart';
import 'fsrs_engine.dart';
import 'review_haptics.dart';
import 'review_state.dart';

typedef ReviewActivitySnapshot = ({bool available, DateTime? latest});
typedef _RecentReviews = ({
  List<ReviewLogEntry> reviews,
  ReviewActivitySnapshot activity,
});

typedef _RatingSession = ({
  ReviewState state,
  int loadToken,
  int generation,
  String? ownerScope,
  String? ownerId,
});

/// A study action that failed before enqueue or that native storage
/// confirmed was absent after a write error. Nothing was sent and the
/// user has been told.
class StudyActionNotSavedException implements Exception {
  final Object cause;
  const StudyActionNotSavedException(this.cause);

  @override
  String toString() => 'Recall could not save the study action ($cause).';
}

/// A rating or flag whose native write threw and whose follow-up native read
/// failed too, so it may or may not be stored. The user has been told.
class StudyActionUnconfirmedException implements Exception {
  final Object cause;
  const StudyActionUnconfirmedException(this.cause);

  @override
  String toString() => 'Recall could not confirm the study action ($cause).';
}

class _SignOutAttempt {
  final int sessionGeneration;
  late final Future<void> task;
  Future<void>? signedOutRelease;

  _SignOutAttempt(this.sessionGeneration);
}

/// Owns auth + the study session: gates on the signed-in user, loads the queue
/// (cloud, with an offline cache fallback), flips cards, schedules ratings with
/// FSRS, and persists each review through a durable outbox so a review done
/// offline is never lost.
///
/// Latency contract (the iPhone PWA lives or dies by this):
///  - a cold open paints the cached snapshot immediately and refreshes from
///    the network in the background;
///  - rating a card never waits on the network — the outbox flush runs behind
///    the already-advanced UI.
///
/// Also owns two per-review niceties:
///  - time-on-card: a wall-clock stopwatch starts when a card's front becomes
///    visible and stops at the rating tap (revealing the answer does not
///    reset it), stamped into the review as `elapsed_ms`;
///  - recent ratings remain undoable while held in the durable local outbox.
class ReviewController extends ChangeNotifier {
  /// Shown in the study header when device storage refused a rating or flag,
  /// or a thrown write left nothing in native truth. Nothing was saved, so
  /// the card stays on screen for a redo.
  static const saveRefusedNotice = "Couldn't save that — try again.";

  /// Shown when a thrown write could not be checked against native truth.
  /// It may be stored, so a redo of the same rating reuses its id.
  static const saveUnconfirmedNotice =
      "Couldn't confirm that save — try again.";

  static const ratingIntervalsChangedNotice = 'Intervals changed. Tap again.';

  // Every Undo ends in one of three ways: done, too late or not saved. The
  // last two always say so, and so does a done one that shows no card.
  static const undoneNotice = 'Undone.';
  static const undoSentNotice =
      'That rating is already sent, so it can’t be undone.';
  static const undoMaybeSentNotice =
      'That rating may already be sent, so it can’t be undone.';
  static const undoNotSavedNotice = 'Couldn’t undo. Try again.';

  static const interactiveReviewSyncDelay = Duration(minutes: 1);
  static const interactiveReviewUndoLimit = 3;

  static const _accountSetupError =
      'Couldn’t open your account just now. Try again.';
  static const _offlineLoadError =
      'Recall can’t be reached, and no cards are saved here yet.';
  static const _serverLoadError =
      "Recall's server returned an error. Try again later.";

  final RecallApi api;
  final FsrsEngine engine;
  final LocalReviewStore store;
  final ReviewHaptics haptics;
  final OperationalEventRecorder diagnostics;

  /// Wall clock, injectable so tests can drive the elapsed-time stopwatch.
  final DateTime Function() clock;

  /// How long one review send may take before the flush gives up on it and
  /// leaves it queued. Sign-out and [syncPending] also stop waiting on a flag
  /// send after it (see [_flushFlagOutboxBounded]).
  /// Injectable so tests need not wait the full bound.
  final Duration reviewSendTimeout;
  final VoidCallback? onReviewEnqueued;
  final Future<void> Function(Future<void> Function()) _withReviewProducer;

  /// Keep a small rolling window local while studying. Older ratings sync as
  /// the window advances; a pause eventually sends the remaining ratings.
  /// The interactive app configures this window at its composition root;
  /// zero retains immediate delivery for noninteractive callers.
  final Duration reviewSyncDelay;
  final int reviewUndoLimit;

  /// Study preferences (new-card limit, retention, ordering). Optional so the
  /// existing test harness can construct the controller without one.
  final RecallPrefsController? prefs;
  final Future<void> Function()? beforeSessionLoad;
  final void Function(String ownerId)? onTokenRefreshedDuringSetup;
  final Future<void> Function()? afterSignOut;
  final Future<void> Function()? afterSignIn;
  final Future<void> Function(Future<void> Function())? withDueChange;
  StreamSubscription<AuthState>? _authSub;
  String? _activeUserId;
  String? _sessionSetupOwner;
  Future<void>? _sessionSetupTask;
  int _sessionSetupGeneration = 0;
  Future<void>? _signedOutReleaseTask;

  /// The signed-in session whose account setup did not complete. A reload of
  /// that session re-runs the setup instead of loading without its scope.
  ({String ownerId, int generation})? _failedSessionSetup;

  ReviewController({
    required this.api,
    required this.engine,
    required this.store,
    this.prefs,
    this.beforeSessionLoad,
    this.onTokenRefreshedDuringSetup,
    this.afterSignOut,
    this.afterSignIn,
    this.withDueChange,
    ReviewHaptics? haptics,
    OperationalEventRecorder? diagnostics,
    DateTime Function()? clock,
    this.onReviewEnqueued,
    Future<void> Function(Future<void> Function())? reviewProducer,
    this.reviewSendTimeout = const Duration(seconds: 15),
    this.reviewSyncDelay = Duration.zero,
    this.reviewUndoLimit = 1,
  }) : assert(!reviewSyncDelay.isNegative),
       assert(reviewUndoLimit > 0),
       haptics = haptics ?? ReviewHaptics.forPlatform(),
       diagnostics = diagnostics ?? RecallDiagnostics.instance,
       clock = clock ?? DateTime.now,
       _withReviewProducer = reviewProducer ?? withLocalReviewProducer {
    // Supabase emits auth errors (e.g. an offline token refresh) as STREAM
    // errors; without onError they rethrow and can crash the app. Swallow them —
    // an active session going offline should fall back to the cache, not die.
    _authSub = api.onAuthStateChange.listen(
      _onAuthChanged,
      onError: (Object _) {
        unawaited(
          this.diagnostics.record(
            level: OperationalLevel.error,
            component: OperationalComponent.auth,
            operation: OperationalOperation.observeAuthState,
            outcome: OperationalOutcome.failed,
            causeCode: OperationalCauseCode.authStreamError,
            retryable: true,
          ),
        );
      },
    );
    prefs?.addListener(_onPrefsChanged);
  }

  RecallPrefs get _activePrefs => prefs?.value ?? const RecallPrefs();
  RecallPrefs? _appliedPrefs;

  /// React to a settings change: keep the engine's retention in lockstep and
  /// reload the queue when a queue-shaping field (limit/order/per-deck) moved.
  void _onPrefsChanged() {
    final p = prefs;
    if (p == null) return;
    final next = p.value;
    final prev = _appliedPrefs;
    _appliedPrefs = next;

    engine.setDesiredRetention(next.desiredRetention);
    _invalidateRatingPreview();

    // Only reload once a session-driven load has happened. On the initial
    // startup hydration (prefs.load() before any queue load) the auth-driven
    // load() reads prefs.value directly, so a reload here would be premature.
    final queueAffecting = prev == null || !prev.sameQueueShape(next);
    // An open website periodically receives settings from other devices.
    // Keep a revealed/in-progress card, its timer and undo state in place;
    // the next explicit or idle refresh reads the new queue preferences.
    final preserveActiveCard = p.applyingCloudUpdate && _state.current != null;
    if (queueAffecting && _sessionLoaded && !preserveActiveCard) {
      unawaited(refresh());
    } else {
      notifyListeners();
    }
  }

  ReviewState _state = const ReviewState(loading: false);
  final Map<String, DailyReviewEvent> _dailyEvents = {};
  int _dailyEventsRevision = 0;
  // Receipts for the current load. Keep the pre-fetch flush separate from
  // sends overlapping the queries: only the latter invalidate the count.
  List<Map<String, dynamic>>? _loadReceipts;
  Timer? _studyDayTimer;
  ({StudyDayWindow day, int revision, int count})? _dailyCount;

  int get _reviewedToday {
    final now = clock();
    final cached = _dailyCount;
    if (cached != null &&
        cached.revision == _dailyEventsRevision &&
        cached.day.contains(now)) {
      return cached.count;
    }
    final day = StudyDay.window(now);
    final count = _dailyEvents.values
        .where((event) => day.contains(event.at))
        .length;
    _dailyCount = (day: day, revision: _dailyEventsRevision, count: count);
    return count;
  }

  ReviewState get state {
    final count = _reviewedToday;
    return _state.reviewedToday == count
        ? _state
        : _state.copyWith(reviewedToday: count);
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_studyDayTimer == null) _scheduleStudyDayReset();
    _state = _withSteps(_state);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _stepTimer?.cancel();
      _studyDayTimer?.cancel();
      _studyDayTimer = null;
      _invalidateRatingPreview();
    }
  }

  void _scheduleStudyDayReset() {
    _studyDayTimer?.cancel();
    final now = clock();
    _studyDayTimer = Timer(StudyDay.end(now).difference(now), () {
      _set(_state);
      if (hasListeners) _scheduleStudyDayReset();
    });
  }

  void _mergeDailyEvents(Iterable<DailyReviewEvent?> events) {
    for (final event in events) {
      if (event != null) {
        _dailyEvents[event.key] = event;
      }
    }
  }

  Future<void> _refreshDailyEvents({
    required int loadToken,
    List<ReviewLogEntry>? cloud,
  }) async {
    try {
      var replacement = cloud;
      while (loadToken == _loadSequence) {
        final revision = _dailyEventsRevision;
        final events = await store.dailyReviewEvents(
          now: clock(),
          replaceCloud: replacement != null,
          merge:
              replacement
                  ?.map(DailyReviewEvent.fromLog)
                  .whereType<DailyReviewEvent>() ??
              const [],
        );
        replacement = null;
        if (loadToken != _loadSequence) return;
        // A rating/Undo may have committed while the read was returning.
        if (revision != _dailyEventsRevision) continue;
        _dailyEventsRevision++;
        _dailyEvents.clear();
        _mergeDailyEvents(events);
        _set(_state);
        return;
      }
    } catch (_) {
      debugPrint('Recall: daily review cache unavailable');
    }
  }

  User? get currentUser => api.currentUser;

  /// Changes whenever a same-day local remediation item is enqueued. UI
  /// surfaces use this to refresh their disposable queue after a rating.
  int _remediationRevision = 0;
  int get remediationRevision => _remediationRevision;

  // Learning steps belong to the selected stream, independent of its
  // session slice. Keep them here until rated, even after they become due.
  final _steps = <int, ReviewCard>{};
  Timer? _stepTimer;

  List<ReviewCard> _sessionCards(List<ReviewCard> cards) {
    final ordinary = <ReviewCard>[];
    for (final card in cards) {
      if (card.isTimedStep) {
        _steps[card.id] = card;
      } else {
        _steps.remove(card.id);
        ordinary.add(card);
      }
    }
    return ordinary;
  }

  void _rememberStep(ReviewCard card, Map<String, dynamic> entry) {
    // Cache the scheduler result, never the pre-rating validation card.
    _steps.remove(card.id);
    if (entry['state'] == 1 || entry['state'] == 3) {
      _steps[card.id] = _scheduledCard(card, entry);
    }
  }

  ReviewCard _scheduledCard(ReviewCard card, Map<String, dynamic> entry) =>
      ReviewCard.fromJson({
        ...card.toJson(),
        ...entry,
        'content_revalidation_pending':
            card.contentRevalidationPending &&
            entry['rating'] == Rating.again.value,
      });

  // All modes pass through this final projection. Preserve the visible
  // question and the consumed prefix (Undo indexes), then serve due steps.
  ReviewState _withSteps(ReviewState next) {
    _stepTimer?.cancel();
    if (_disposed || next.loading || next.error != null || _steps.isEmpty) {
      return next;
    }
    final now = clock();
    final ready = <ReviewCard>[];
    DateTime? wakeAt;
    final hidden = _hiddenCardIds;
    for (final step in _steps.values) {
      if (hidden.contains(step.id)) continue;
      final due = step.due!;
      if (!due.isAfter(now)) {
        ready.add(step);
      } else if (wakeAt == null || due.isBefore(wakeAt)) {
        wakeAt = due;
      }
    }
    if (wakeAt != null && hasListeners) {
      _stepTimer = Timer(wakeAt.difference(now), () => _set(_state));
    }
    if (ready.isEmpty) return next;
    ready.sort((a, b) => a.due!.compareTo(b.due!));
    final current = next.current;
    final keep =
        current != null &&
        (identical(current, _state.current) ||
            identical(current, _returned) ||
            _undoInFlight);
    if (keep) ready.removeWhere((card) => card.id == current.id);
    final at = next.index + (keep ? 1 : 0);
    final queue = [
      ...next.queue.take(at),
      ...ready,
      ...next.queue.skip(at).where((card) => !_steps.containsKey(card.id)),
    ];
    return listEquals(queue, next.queue) ? next : next.copyWith(queue: queue);
  }

  void _set(ReviewState next) {
    next = _withSteps(next);
    // Every state transition funnels through here, so this is the one spot
    // that can reliably notice "a different card's front is now on screen"
    // and restart the elapsed-time stopwatch. Metadata-only updates (sync
    // badge ticks, flips) keep the same current card and leave it running.
    final current = next.current;
    if (current?.id != _timedCardId) {
      _timedCardId = current?.id;
      _cardShownAt = current == null ? null : clock();
    }
    if (!identical(current, _state.current) ||
        next.showBack != _state.showBack ||
        next.loading != _state.loading) {
      _invalidateRatingPreview();
    }
    _state = _withUndoState(next.copyWith(reviewedToday: _reviewedToday));
    notifyListeners();
  }

  // --- Auth ---

  void _onAuthChanged(AuthState change) {
    final user = api.currentUser;
    if (user == null || change.event == AuthChangeEvent.signedOut) {
      // Signed out — drop the session state and show the login gate.
      RecallReadCache.of(api).clear();
      final signOutAttempt = _signOutAttempt;
      final signedOutGeneration = _sessionSetupGeneration;
      _sessionSetupGeneration++;
      _activeUserId = null;
      _sessionSetupOwner = null;
      _sessionLoaded = false;
      final release = _releaseAfterAuthSignOut();
      if (signOutAttempt?.sessionGeneration == signedOutGeneration) {
        signOutAttempt!.signedOutRelease = release;
      }
      unawaited(release);
      _invalidateActiveSession();
      engine.resetToDefaults();
      _undoHistory.clear(); // the session (and its undo snapshot) is gone
      _hideUndo = null;
      _set(const ReviewState(loading: false));
      // Auth events can be queued: a new login may already be current when
      // the old signedOut event is delivered. It is still a new session even
      // when that login has the same UID.
      if (user != null) {
        _activeUserId = user.id;
        _startSignedInSession(user.id);
      }
    } else {
      // A provider can switch accounts without emitting an intermediate local
      // sign-out. Do not let the old queue, due count, or review activity drive
      // the new owner's reminder while that owner's data is loading.
      final newSession =
          change.event == AuthChangeEvent.signedIn && _activeUserId == user.id;
      if (_activeUserId != user.id || newSession) {
        // Shared Stats/Read aggregates belong to the previous owner.
        RecallReadCache.of(api).clear();
        _sessionSetupGeneration++;
        if (_activeUserId != null) {
          _sessionLoaded = false;
          _sessionSetupOwner = null;
          _invalidateActiveSession();
          engine.resetToDefaults();
          _set(const ReviewState(loading: false));
        }
      }
      _activeUserId = user.id;
      final refreshDuringSetup = onTokenRefreshedDuringSetup;
      if (change.event == AuthChangeEvent.tokenRefreshed &&
          _sessionSetupOwner == user.id &&
          _sessionSetupTask != null &&
          refreshDuringSetup != null) {
        // The first queue load can still be running after preferences are
        // ready. Rebind immediately and let listeners republish the count.
        refreshDuringSetup(user.id);
        notifyListeners();
        return;
      }
      _startSignedInSession(user.id);
    }
  }

  void _startSignedInSession(String ownerId, {bool retry = false}) {
    if (_sessionSetupOwner == ownerId && _sessionSetupTask != null) return;
    final generation = _sessionSetupGeneration;
    late final Future<void> task;
    task = _prepareSignedInSession(ownerId, generation, retry: retry)
        .whenComplete(() {
          if (identical(_sessionSetupTask, task)) {
            _sessionSetupTask = null;
            _sessionSetupOwner = null;
          }
        });
    _sessionSetupOwner = ownerId;
    _sessionSetupTask = task;
    unawaited(task);
  }

  /// A [retry] (the user's Retry after a failed setup) always reloads the
  /// queue once the setup succeeds; its spinner is already showing.
  Future<void> _prepareSignedInSession(
    String ownerId,
    int generation, {
    bool retry = false,
  }) async {
    // Supabase can emit a new signed-in session while the previous account's
    // native reminder and local preference cleanup is still running. Never
    // activate the new owner until that account-scoped release has completed,
    // otherwise the old cleanup could clear the new owner's state.
    final signedOutRelease = _signedOutReleaseTask;
    if (signedOutRelease != null) {
      await signedOutRelease;
      if (identical(_signedOutReleaseTask, signedOutRelease)) {
        _signedOutReleaseTask = null;
      }
    }
    if (api.currentUser?.id != ownerId ||
        _sessionSetupGeneration != generation) {
      return;
    }

    try {
      // Account-scoped local preferences are a queue input. Wait for that local
      // read, but let their cloud replay/refresh run independently so a slow or
      // offline network can never hold the study shell on startup.
      await beforeSessionLoad?.call();
    } catch (_) {
      if (api.currentUser?.id == ownerId &&
          _sessionSetupGeneration == generation) {
        _failedSessionSetup = (ownerId: ownerId, generation: generation);
        _set(
          _state.copyWith(
            loading: false,
            authSubmitting: false,
            error: _accountSetupError,
          ),
        );
      }
      return;
    }
    if (api.currentUser?.id != ownerId ||
        _sessionSetupGeneration != generation) {
      return;
    }
    _failedSessionSetup = null;

    unawaited(_afterSignIn());
    if (retry) {
      await _loadSafely(deckId: _state.deckFilter, sessionReady: true);
    } else if (_state.queue.isEmpty && !_state.loading) {
      await _loadSafely(sessionReady: true);
    } else {
      notifyListeners();
    }
  }

  Future<void> _afterSignIn() async {
    try {
      await afterSignIn?.call();
    } catch (_) {
      debugPrint('Recall: reminder re-arm failed (non-fatal)');
    }
  }

  Future<void> _releaseAfterAuthSignOut() {
    final existing = _signedOutReleaseTask;
    if (existing != null) return existing;
    final task = _runSignedOutRelease();
    _signedOutReleaseTask = task;
    return task;
  }

  Future<void> _runSignedOutRelease() async {
    try {
      final callback = afterSignOut;
      if (callback != null) {
        await callback();
      } else {
        await prefs?.releaseOwner();
      }
    } catch (_) {
      debugPrint('Recall: signed-out resource release failed (non-fatal)');
    }
  }

  Future<void> signIn({required String email, required String password}) async {
    _set(_state.copyWith(authSubmitting: true, error: null));
    try {
      await api.signIn(email: email, password: password);
      // _onAuthChanged fires on success and loads the queue.
    } catch (e) {
      _set(_state.copyWith(authSubmitting: false, error: _authMessage(e)));
    }
  }

  _SignOutAttempt? _signOutAttempt;
  final Map<Future<void>, int> _studyActionTasks = {};

  /// Admit before the first producer await so sign-out can close ingress and
  /// join every action that could still append a review, flag, or withdrawal.
  Future<void> _runStudyAction(
    Future<void> Function() action, {
    bool changesDue = false,
  }) {
    if (_signOutAttempt?.sessionGeneration == _sessionSetupGeneration) {
      return Future.value();
    }
    final sessionGeneration = _sessionSetupGeneration;
    final completion = Completer<void>();
    late final Future<void> task;
    task = completion.future.whenComplete(() => _studyActionTasks.remove(task));
    _studyActionTasks[task] = sessionGeneration;
    // A body's synchronous notification can itself initiate sign-out. Record
    // admission before invoking it, including before that first notification.
    final run = changesDue ? _runWithDueChange(action) : action();
    run.then(completion.complete, onError: completion.completeError);
    return task;
  }

  Future<void> _runWithDueChange(Future<void> Function() action) =>
      withDueChange?.call(action) ?? action();

  Future<void> signOut() {
    final existing = _signOutAttempt;
    if (existing?.sessionGeneration == _sessionSetupGeneration) {
      return existing!.task;
    }
    // Install the barrier synchronously, before _runSignOut can yield. A
    // failed drain/auth release reopens ingress for the preserved session.
    final attempt = _SignOutAttempt(_sessionSetupGeneration);
    final completion = Completer<void>();
    attempt.task = completion.future.whenComplete(() {
      if (identical(_signOutAttempt, attempt)) _signOutAttempt = null;
    });
    _signOutAttempt = attempt;
    _runSignOut(
      attempt,
    ).then(completion.complete, onError: completion.completeError);
    return attempt.task;
  }

  Future<void> _runSignOut(_SignOutAttempt attempt) async {
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    bool stillOwnsSession() =>
        attempt.sessionGeneration == _sessionSetupGeneration &&
        ownerScope == store.activeOwnerScope &&
        ownerId == api.currentUser?.id &&
        (!store.ownerAware ||
            (ownerId != null && store.isActiveOwner(ownerId)));
    void requireSameOwner() {
      if (!stillOwnsSession()) {
        throw StateError('Recall account changed while signing out.');
      }
    }

    // Sign-out is deliberately fail-closed: an offline review is user data,
    // not disposable cache. Settle admitted producers before flushing their
    // durable actions; joining senders alone cannot cover an ID/write await.
    await Future.wait<void>([
      for (final entry in _studyActionTasks.entries)
        if (entry.value == attempt.sessionGeneration) entry.key,
    ]);
    requireSameOwner();
    await Future.wait<void>([_flushOutbox(), _flushFlagOutboxBounded()]);
    requireSameOwner();
    // Don't leave one user's snapshot/outbox on disk for the next person on a
    // shared browser — RLS protects the cloud, but the device cache is global.
    try {
      await store.clear(
        ownerScope: ownerScope,
        requireEmptyOutboxes: true,
        canClear: () {
          if (!stillOwnsSession()) return false;
          // The store calls this only after proving both outboxes empty in
          // its lock. Expire late snapshot writes before removing any cache;
          // a pending-action refusal keeps the existing session/Undo intact.
          _invalidateActiveSession();
          return true;
        },
      );
    } on LocalOutboxNotEmptyException catch (error) {
      throw PendingSyncException(
        pendingReviews: error.pendingReviews,
        pendingFlags: error.pendingFlags,
      );
    }
    requireSameOwner();
    await api.signOut(); // _onAuthChanged then resets in-memory state
    // Native delivery is account-scoped. Cancel only after the cloud/auth
    // session has actually been released; an offline/failed sign-out above
    // keeps the reminder armed instead of silently disabling every channel.
    // The auth event owns this release. A later account may already have
    // finished preparing while the old remote logout was still pending.
    final release = attempt.signedOutRelease;
    if (release != null) {
      await release;
    } else if (api.currentUser == null &&
        _sessionSetupGeneration == attempt.sessionGeneration) {
      // Also cover an auth adapter whose signedOut event is delivered after
      // its signOut future. That event will join this same local release.
      await _releaseAfterAuthSignOut();
    }
  }

  void _invalidateActiveSession() {
    _stepTimer?.cancel();
    _steps.clear();
    _loadSequence++;
    _interactionGeneration++;
    _catchUpRatingProgress = null;
    _catchUpProgressRevision++;
    _loadReceipts = null;
    _dailyEvents.clear();
    _dailyEventsRevision++;
    _undoHistory.clear();
    _hideUndo = null;
    _returned = null;
    // The next session never waits for this one's Undo.
    _undoRun = null;
    _undoingId = null;
    _ratedCatchUpCardIds.clear();
    _ratedCards.clear();
    _hiddenFlags = const {};
    _likedFlags = [];
    _unconfirmedLikeEntry = null;
    _likesRevision++;
    _hidesInFlight.clear();
    _hiddenEditsDuringRead = null;
    _aheadSession = false;
    _studyPace = null;
    _flagNoticeTimer?.cancel();
    _flagNotice = null;
    _upcomingDue = null;
  }

  String _authMessage(Object e) {
    if (e is AuthException && e.code == 'invalid_credentials') {
      return 'Wrong email or password.';
    }
    // Without a status nothing answered: no internet, or Recall out of reach.
    if (e is AuthRetryableFetchException && e.statusCode == null) {
      return 'No connection. Check your internet and try again.';
    }
    return 'Couldn’t sign in. Try again.';
  }

  // --- Study ---

  /// Bumped on every user interaction with the current queue (flip/rate).
  /// A network load that finishes on a stale generation must not clobber the
  /// session the user is mid-way through — it only refreshes the metadata.
  int _interactionGeneration = 0;

  /// Bumped on every load() call. A load that finishes after a newer load
  /// started (e.g. the cold all-decks fetch completing after a deck switch)
  /// is superseded and must not write anything — otherwise the UI could show
  /// the selected deck's filter over another deck's queue.
  int _loadSequence = 0;

  Future<void> initialize() => _loadSafely();

  /// [sessionReady] is set by the account setup itself, which must load the
  /// queue directly rather than wait on (or re-run) its own setup.
  Future<void> _loadSafely({
    int? deckId,
    bool keepReviewed = true,
    bool sessionReady = false,
  }) async {
    try {
      await (sessionReady
          ? _loadQueue(deckId: deckId, keepReviewed: keepReviewed)
          : load(deckId: deckId, keepReviewed: keepReviewed));
    } on LocalOutboxCorruptException {
      // Durable writes must fail closed, but malformed local storage must not
      // become another startup crash. Stop the session and surface a stable
      // recovery message without overwriting the damaged outbox.
      _set(
        _state.copyWith(
          loading: false,
          error:
              'Recall couldn’t read the ratings saved on this phone, so it '
              'stopped to keep them safe. Don’t uninstall it.',
        ),
      );
    }
  }

  /// True once at least one session-driven load() has run — gates prefs-change
  /// reloads so startup hydration doesn't reload before there's a session.
  bool _sessionLoaded = false;

  // Bonus batches must not replace the ordinary offline snapshot.
  bool _aheadSession = false;

  /// The full, outbox-filtered queue from the latest successful fetch. The
  /// active catch-up view slices this list; keeping it separate means an
  /// opt-in/out choice never needs a server round-trip or loses the remainder
  /// behind the daily cap.
  List<ReviewCard> _catchUpSourceQueue = const [];

  /// His middle time per card from the recent review read; null when that
  /// read failed or holds too few timed reviews to say (see [StudyPace]).
  Duration? _studyPace;
  Duration? get studyPace => _studyPace;

  /// Again-rated validations stay in the source for future offline sessions.
  /// Local catch-up choices must not present those pre-rating objects again
  /// after their delivered reviews have left the outbox.
  final Set<int> _ratedCatchUpCardIds = {};

  /// Rated since this account opened the app. They have left the saved queue,
  /// but search still finds them.
  Iterable<ReviewCard> get ratedCards => _ratedCards.values;
  final Map<int, ReviewCard> _ratedCards = {};

  /// Invalidates catch-up reads that started before a local rating finished
  /// saving progress. A refresh must rebuild from that saved progress rather
  /// than publish an older read over the rating's completed slot.
  int _catchUpProgressRevision = 0;

  /// An in-flight refresh can discover more due cards after a rating exhausts
  /// the cached source. Keep that rating's active-plan progress for this exact
  /// load so the larger source can continue the same episode. A later load,
  /// deck switch, or account invalidation has a different token.
  ({int loadToken, String? ownerScope, CatchUpLocalState state})?
  _catchUpRatingProgress;

  // A view does not expose its calendar day. Bind only views we constructed
  // from known progress, and consult the binding only for the published view.
  final _catchUpViewDays =
      Expando<({int loadToken, String? ownerScope, String dayKey})>();

  CatchUpView _bindCatchUpViewDay(CatchUpView view, DateTime now) {
    _catchUpViewDays[view] = (
      loadToken: _loadSequence,
      ownerScope: store.activeOwnerScope,
      dayKey: BacklogCatchUp.dayKey(now),
    );
    return view;
  }

  /// Due times of scheduled automatic-deck cards with their deck, read once
  /// per session and study day so the catch-up finish date can count cards
  /// that come due meanwhile. Memory only; never persisted or sent anywhere.
  ({String? ownerScope, String dayKey, List<({int deckId, DateTime due})> due})?
  _upcomingDue;

  /// Decks admitted to the normal all-decks stream by the latest deck read.
  /// A direct deck selection bypasses this set so optional curricula remain
  /// fully reviewable when the learner opens them explicitly.
  Set<int> _automaticDeckIds = const {};

  /// Cards kept out of the queue by an unresolved "don't like" or "delete"
  /// flag. Server open flags are the truth; the local copy covers flags that
  /// have not synced yet and offline cold starts.
  Set<HiddenFlag> _hiddenFlags = const {};
  Set<int> get hiddenCardIds => _hiddenCardIds;
  Set<int> get _hiddenCardIds => {
    for (final flag in _hiddenFlags) flag.cardId,
    ..._hidesInFlight,
  };
  List<Map<String, dynamic>> _likedFlags = [];
  int _likesRevision = 0;
  bool _likeInFlight = false;
  Map<String, dynamic>? _unconfirmedLikeEntry;
  bool get likeInFlight => _likeInFlight;
  bool get currentLiked =>
      _likedFlags.any((flag) => flag['card_id'] == _state.current?.id);

  /// Hides whose durable flag write is still in flight. A reload that
  /// re-reads storage meanwhile must keep them hidden.
  final Set<int> _hidesInFlight = {};
  // Only the current refresh needs to remember local actions that committed
  // while its outbox and server reads were in flight.
  Map<HiddenFlag, bool>? _hiddenEditsDuringRead;

  Future<void> load({int? deckId, bool keepReviewed = true}) {
    final ownerId = api.currentUser?.id;
    if (ownerId != null) {
      final failed = _failedSessionSetup;
      if (failed != null &&
          failed.ownerId == ownerId &&
          failed.generation == _sessionSetupGeneration) {
        return _retrySessionSetup(ownerId);
      }
      final setup = _sessionSetupTask;
      if (setup != null &&
          _sessionSetupOwner == ownerId &&
          !_flushStillOwnsSession(ownerId, store.activeOwnerScope)) {
        // This account is still being prepared; that setup loads the queue.
        return setup;
      }
    }
    return _loadQueue(deckId: deckId, keepReviewed: keepReviewed);
  }

  /// Re-runs the account setup that failed for [ownerId]'s session, then
  /// loads its queue. Every outcome clears the spinner it shows.
  Future<void> _retrySessionSetup(String ownerId) async {
    final running = _sessionSetupTask;
    if (running != null && _sessionSetupOwner == ownerId) {
      await running; // a Retry is already in progress
      return;
    }
    final generation = _sessionSetupGeneration;
    final loadToken = _loadSequence;
    _set(_state.copyWith(loading: true, error: null, authSubmitting: false));
    _startSignedInSession(ownerId, retry: true);
    final setup = _sessionSetupTask;
    if (setup != null) await setup;
    // The setup returned without loading (the session changed under it) and
    // nothing else has taken over the state.
    if (generation == _sessionSetupGeneration &&
        loadToken == _loadSequence &&
        _state.loading) {
      _set(_state.copyWith(loading: false));
    }
  }

  Future<void> _loadQueue({int? deckId, bool keepReviewed = true}) =>
      _runWithDueChange(
        () => _loadQueueWithCurrentCount(
          deckId: deckId,
          keepReviewed: keepReviewed,
        ),
      );

  Future<void> _loadQueueWithCurrentCount({
    required int? deckId,
    required bool keepReviewed,
  }) async {
    // A same-deck reload must not invalidate a tap waiting for the native
    // producer lease. Switching deck or owner still cancels that producer.
    final rating = _ratingSave;
    if (rating != null &&
        rating.loadToken == _loadSequence &&
        deckId == _state.deckFilter) {
      final previous = _loadSequence;
      final ownsSession = _sessionGuard();
      _set(_state.copyWith(loading: true));
      final saved = await rating.done;
      if (previous != _loadSequence || !ownsSession()) return;
      if (!saved) {
        // Keep the revealed answer and the notice so it can be retried.
        _set(_state.copyWith(loading: false));
        return;
      }
    }
    _sessionLoaded = true;
    final loadToken = ++_loadSequence;
    var undone = _undone;
    // Only a load overlapping Undo may keep its restored question in front.
    // A later server queue can exclude it or schedule it for the future.
    if (!_undoInFlight) _returned = null;
    if (_undoInFlight) {
      await _undoSettled();
      if (loadToken != _loadSequence) return;
    }
    // NB: load() always applies [deckId] as the new filter (null = all decks),
    // so any difference from the current filter is a deck switch.
    final deckChanged = deckId != _state.deckFilter;
    if (deckChanged) {
      // Undo ends with the deck it belongs to. A refresh of the same deck
      // keeps it: only sending a rating can take that away.
      _undoHistory.clear();
      _hideUndo = null;
      _returned = null;
      if (undone != _undone) _showFlagNotice(undoneNotice);
      _queueSession++;
      _steps.clear();
      _aheadSession = false;
      _ratedCatchUpCardIds.clear();
    }
    _set(
      _state.copyWith(
        loading: true,
        error: null,
        authSubmitting: false,
        deckFilter: deckId,
        // Switching decks drops the old deck's cards right away so the study
        // screen shows the loading state, not a stale queue.
        queue: deckChanged ? const [] : null,
        index: deckChanged ? 0 : null,
        showBack: deckChanged ? false : null,
        reviewedThisSession: keepReviewed ? null : 0,
        // A normal load re-arms "Keep going" — the ahead window moved.
        aheadExhausted: false,
      ),
    );
    // Cold start: paint the cached snapshot immediately (a card in hand beats
    // a spinner) and let the network fetch below replace it in the background.
    // Not on a deck switch — the snapshot holds the previous filter's queue.
    Set<HiddenFlag>? cachedHidden;
    do {
      await _undoSettled();
      undone = _undone;
      cachedHidden = await _loadHiddenCardsQuietly();
      if (loadToken != _loadSequence) return; // superseded by a newer load
    } while (_undoCameIn(undone));
    if (cachedHidden == null) {
      _settleLoadWithoutAccountScope();
      return;
    }
    _hiddenFlags = cachedHidden;
    await _refreshDailyEvents(loadToken: loadToken);
    if (loadToken != _loadSequence) return;
    await _loadLikedFlags();
    if (loadToken != _loadSequence) return;
    var snapshotPainted = false;
    if (!deckChanged && _state.queue.isEmpty) {
      final saved = await _savedSession(loadToken);
      if (loadToken != _loadSequence) return; // superseded by a newer load
      if (saved != null && saved.snapshot.queue.isNotEmpty) {
        final (:snapshot, :pending, :queue, :catchUp) = saved;
        final shown = _replaceQueue(queue, catchUp);
        final pendingLastReviewedAt = _latestPendingReviewAt(pending);
        _set(
          _state.copyWith(
            // If every cached card is still pending sync, keep the loading
            // state until the fetch resolves instead of briefly announcing
            // "All caught up". The final empty state uses the existing screen.
            loading: shown.isEmpty,
            decks: snapshot.decks,
            queue: shown,
            index: 0,
            showBack: false,
            pendingSync: pending.length,
            globalDueCount: snapshot.globalDueCount,
            globalDueUpdatedAt: snapshot.globalDueUpdatedAt,
            catchUp: catchUp,
            lastReviewedAt: _latestReviewAt(
              _state.lastReviewedAt,
              pendingLastReviewedAt,
            ),
            reviewActivityKnown:
                _state.reviewActivityKnown || pendingLastReviewedAt != null,
          ),
        );
        snapshotPainted = true;
      }
    }

    // Push queued reviews before fetching so the fetched queue excludes them.
    // The snapshot (if any) is already on screen, so this no longer delays
    // first paint the way it used to.
    final flushed = _loadReceipts = <Map<String, dynamic>>[];
    try {
      await _flushOutbox();
    } on LocalOutboxCorruptException {
      rethrow; // Keep the existing fail-closed recovery for damaged records.
    } catch (_) {
      if (loadToken != _loadSequence) return;
      // A local read/attempt/ACK write can fail even after the server accepted
      // a review. Keep its durable event for replay and offer Retry instead of
      // letting startup escape with loading still true. This is not evidence
      // that the network is offline.
      _set(
        _state.copyWith(
          loading: false,
          error:
              'Your last ratings couldn’t be sent yet. They’re safe on this '
              'phone. Try again.',
        ),
      );
      return;
    } finally {
      if (identical(_loadReceipts, flushed)) _loadReceipts = null;
    }
    // Flags have no bearing on the fetched queue, so drain them off the
    // critical path — never let a flag flush delay the load.
    _syncInBackground(_flushFlagOutbox());
    _syncInBackground(_refreshLikedFlags());

    if (loadToken != _loadSequence) return;
    final delivered = _loadReceipts = <Map<String, dynamic>>[];
    final generationAtFetch = _interactionGeneration;
    final queueAtFetch = _state.queue;
    final indexAtFetch = _state.index;
    try {
      // Independent round-trips — run them together instead of serially.
      // _refreshFsrsSettings never throws (it falls back to defaults).
      final active = _activePrefs;
      final deckFilter = _state.deckFilter;
      final decksFuture = api.fetchDecks();
      final hiddenFuture = _refreshHiddenCards();
      // A selected deck is queried directly; only the all-decks stream needs
      // the deck read to know which decks are automatic.
      Future<List<ReviewCard>> fetchQueueExcluding(Set<int> hidden) async {
        final includedDeckIds = deckFilter == null
            ? automaticReviewDeckIds(await decksFuture)
            : null;
        return api
            .fetchQueue(
              deckId: deckFilter,
              includedDeckIds: includedDeckIds,
              newLimit: active.newLimitForDeck(deckFilter),
              order: active.newOrder,
              excludeCardIds: hidden,
            )
            .timeout(const Duration(seconds: 45));
      }

      // Exclude the hidden set already known on this device so the queue
      // fetch never waits on the hidden-card read; the fresh server set still
      // filters the result below.
      final knownHidden = _hiddenCardIds;
      final queueFuture = fetchQueueExcluding(knownHidden);
      // The fresh hide set may differ from the cached one the query excluded
      // (flags from another device, or ones the review resolved). Refetch as
      // soon as it is known so hidden cards never use up the limits and
      // resolved ones return now rather than on the next load.
      var refetchExcluded = knownHidden;
      final refetchFuture = () async {
        await hiddenFuture;
        if (loadToken != _loadSequence) return null;
        if (setEquals(knownHidden, _hiddenCardIds)) return null;
        refetchExcluded = _hiddenCardIds;
        return fetchQueueExcluding(refetchExcluded);
      }();
      final globalDueFuture = () async {
        final decks = await decksFuture;
        return _fetchGlobalDueSnapshot(automaticReviewDeckIds(decks));
      }();
      // Display only and off the critical path: the first card never waits
      // for it. It never throws.
      final upcomingDueRead = _refreshUpcomingDue(
        decks: decksFuture,
        globalDue: globalDueFuture,
        hidden: hiddenFuture,
      );
      final results = await Future.wait<Object?>([
        _refreshFsrsSettings(loadToken),
        decksFuture,
        queueFuture,
        globalDueFuture,
        _fetchRecentReviews(),
        hiddenFuture,
        refetchFuture,
      ]);
      if (loadToken != _loadSequence) return; // superseded by a newer load
      final decks = results[1] as List<DeckRow>;
      _automaticDeckIds = automaticReviewDeckIds(decks);
      var fetchedQueue =
          results[6] as List<ReviewCard>? ?? results[2] as List<ReviewCard>;
      final fetchedDue = results[3] as ({int count, DateTime updatedAt})?;
      final recent = results[4] as _RecentReviews;
      final recentReviews = recent.reviews;
      final fetchedActivity = recent.activity;
      _studyPace = fetchedActivity.available
          ? StudyPace.perCard(recentReviews, now: clock())
          : null;
      late List<Map<String, dynamic>> pending;
      late List<ReviewCard> queue;
      late CatchUpView catchUp;
      // An Undo finishes first, and one that comes in while this reads makes
      // it read again: the new queue is built from what that Undo left.
      do {
        await _undoSettled();
        if (loadToken != _loadSequence) return;
        undone = _undone;
        if (!setEquals(refetchExcluded, _hiddenCardIds)) {
          // Hides or undos landed after the early refetch started; query once
          // more with the current set, as the serial path always did.
          refetchExcluded = _hiddenCardIds;
          fetchedQueue = await fetchQueueExcluding(refetchExcluded);
        }
        // A partial flush is deliberately swallowed by _flushOnce. Re-read
        // the outbox after that attempt and never serve a card whose review
        // remains queued locally, even if the server fetch still returns it.
        pending = await store.outbox();
        if (loadToken != _loadSequence) return; // superseded by a newer load
        // The cached queue is studyable during this fetch. A rating delivered
        // meanwhile may already have left the outbox, while this response
        // still contains its old scheduling. Do not cache that consumed card
        // again.
        final consumedDuringFetch =
            identical(queueAtFetch, _state.queue) && _state.index > indexAtFetch
            ? _state.queue
                  .skip(indexAtFetch)
                  .take(_state.index - indexAtFetch)
                  .map((card) => card.id)
                  .toSet()
            : const <int>{};
        final available = _applyPendingSchedules(
          consumedDuringFetch.isEmpty
              ? fetchedQueue
              : [
                  for (final card in fetchedQueue)
                    if (!consumedDuringFetch.contains(card.id)) card,
                ],
          [...delivered, ...pending],
          flushed: flushed,
        );
        if (_interactionGeneration == generationAtFetch) {
          final pendingIds = pending.map((entry) => entry['card_id']).toSet();
          _steps.removeWhere((id, _) => !pendingIds.contains(id));
        }
        // An overlapping Undo owns this question until the next load.
        // Put it in the source used by both the screen and the saved queue.
        final returned = _returned;
        if (returned != null &&
            identical(returned, _state.current) &&
            !_hiddenCardIds.contains(returned.id) &&
            !fetchedQueue.any((card) => card.id == returned.id)) {
          available.insert(0, returned);
        }
        queue = _sessionCards(available);
        catchUp = await _buildCurrentCatchUpView(
          queue,
          recentReviews,
          canWrite: () => loadToken == _loadSequence,
        );
        if (loadToken != _loadSequence) return;
        await _refreshDailyEvents(
          loadToken: loadToken,
          cloud: fetchedActivity.available ? recentReviews : null,
        );
        if (loadToken != _loadSequence) return;
      } while (_undoCameIn(undone));
      final pendingSync = pending.length;
      final pendingLastReviewedAt = _latestPendingReviewAt(pending);
      final lastReviewedAt = _latestReviewAt(
        _state.lastReviewedAt,
        fetchedActivity.available ? fetchedActivity.latest : null,
        pendingLastReviewedAt,
      );
      final reviewActivityKnown =
          _state.reviewActivityKnown ||
          fetchedActivity.available ||
          pendingLastReviewedAt != null;
      final sessionUnchanged = _interactionGeneration == generationAtFetch;
      final shown = sessionUnchanged ? _replaceQueue(queue, catchUp) : null;
      if (shown == null) {
        // A rating can also finish during the catch-up and history reads,
        // after the outbox overlay above. Never let a later Undo of another
        // card restore that consumed copy from the refreshed source.
        queue = [
          for (final card in queue)
            if (!_ratedCatchUpCardIds.contains(card.id)) card,
        ];
        _catchUpSourceQueue = queue;
        _refreshCatchUpUndo(queue, catchUp);
      }
      if (fetchedActivity.available) {
        for (final undo in _undoHistory) {
          undo.previousReviewActivityKnown = true;
          undo.previousLastReviewedAt = _latestReviewAt(
            undo.previousLastReviewedAt,
            fetchedActivity.latest,
          );
        }
      }
      // The aggregate and queue are independent reads. A delivery between
      // them could be in either response. Keep the local count and its age
      // until a clean refresh instead of subtracting a rating twice.
      final useAggregate = sessionUnchanged && delivered.isEmpty;
      final globalDueCount = useAggregate && fetchedDue != null
          ? _globalDueWithoutUnappliedReviews(fetchedDue, pending, fetchedQueue)
          : _state.globalDueCount;
      final globalDueUpdatedAt = useAggregate && fetchedDue != null
          ? fetchedDue.updatedAt
          : _state.globalDueUpdatedAt;
      if (shown != null) {
        _set(
          _state.copyWith(
            loading: false,
            error: null,
            offline: false,
            serverError: false,
            decks: decks,
            queue: shown,
            index: 0,
            showBack: false,
            pendingSync: pendingSync,
            globalDueCount: globalDueCount,
            globalDueUpdatedAt: globalDueUpdatedAt,
            catchUp: catchUp,
            lastReviewedAt: lastReviewedAt,
            reviewActivityKnown: reviewActivityKnown,
          ),
        );
      } else {
        // The user is already studying the snapshot queue; keep their place
        // and refresh only the metadata. The next load() picks up the rest,
        // but cards hidden meanwhile leave the upcoming part right away.
        final hidden = _hiddenCardIds;
        final upcoming = _state.index + 1;
        final retained = _state.queue.length <= upcoming || hidden.isEmpty
            ? null
            : [
                ..._state.queue.take(upcoming),
                for (final card in _state.queue.skip(upcoming))
                  if (!hidden.contains(card.id)) card,
              ];
        _set(
          _state.copyWith(
            loading: false,
            error: null,
            offline: false,
            serverError: false,
            queue: retained,
            decks: decks,
            pendingSync: pendingSync,
            globalDueCount: globalDueCount,
            globalDueUpdatedAt: globalDueUpdatedAt,
            catchUp: catchUp,
            lastReviewedAt: lastReviewedAt,
            reviewActivityKnown: reviewActivityKnown,
          ),
        );
      }
      final sessionGeneration = _sessionSetupGeneration;
      unawaited(
        upcomingDueRead.then(
          (_) => _showUpcomingDue(loadToken, sessionGeneration),
        ),
      );
      // Persist only the front placement from the displayed slice. Keep
      // the full source, including cards beyond the daily catch-up cap.
      final front = _returned;
      if (front != null &&
          shown != null &&
          shown.isNotEmpty &&
          identical(shown.first, front) &&
          queue.indexOf(front) > 0) {
        queue = [
          front,
          for (final card in queue)
            if (card.id != front.id) card,
        ];
      }
      // Persist off the critical path — the UI shouldn't wait on storage.
      unawaited(
        _saveSnapshotQuietly(
          loadToken: loadToken,
          decks: decks,
          queue: queue,
          globalDueCount: globalDueCount,
          globalDueUpdatedAt: globalDueUpdatedAt,
        ),
      );
    } catch (error) {
      if (loadToken != _loadSequence) return; // superseded by a newer load
      // A server reply on a working connection keeps the same saved-queue
      // fallback as offline, but is never described as offline.
      final serverError = _isServerError(error);
      if (_state.queue.isNotEmpty) {
        // A failed refresh retains this exact queue and plan, and the plans
        // an Undo can go back to. Carry their bindings forward without
        // changing the owner or study day.
        for (final plan in [
          _state.catchUp,
          for (final undo in _undoHistory) undo.catchUp,
        ]) {
          final context = _catchUpViewDays[plan];
          if (plan.isActive && context != null && !deckChanged) {
            _catchUpViewDays[plan] = (
              loadToken: loadToken,
              ownerScope: context.ownerScope,
              dayKey: context.dayKey,
            );
          }
        }
        _set(
          _state.copyWith(
            loading: false,
            error: null,
            offline: true,
            serverError: serverError,
          ),
        );
        return;
      }
      if (snapshotPainted) {
        // The initial snapshot was valid but every card may have been filtered
        // as pending. Do not reload its raw queue after a successful flush has
        // emptied the outbox; those cards were already reviewed and delivered.
        _set(
          _state.copyWith(
            loading: false,
            error: null,
            offline: true,
            serverError: serverError,
          ),
        );
        return;
      }
      final saved = await _savedSession(loadToken);
      if (loadToken != _loadSequence) return; // superseded while reading disk
      if (saved != null) {
        final (:snapshot, :pending, :queue, :catchUp) = saved;
        final shown = _replaceQueue(queue, catchUp);
        final pendingLastReviewedAt = _latestPendingReviewAt(pending);
        _set(
          _state.copyWith(
            loading: false,
            error: null,
            offline: true,
            serverError: serverError,
            decks: snapshot.decks,
            queue: shown,
            index: 0,
            showBack: false,
            pendingSync: pending.length,
            globalDueCount: snapshot.globalDueCount,
            globalDueUpdatedAt: snapshot.globalDueUpdatedAt,
            catchUp: catchUp,
            lastReviewedAt: _latestReviewAt(
              _state.lastReviewedAt,
              pendingLastReviewedAt,
            ),
            reviewActivityKnown:
                _state.reviewActivityKnown || pendingLastReviewedAt != null,
          ),
        );
      } else {
        _set(
          _state.copyWith(
            loading: false,
            error: serverError ? _serverLoadError : _offlineLoadError,
            serverError: serverError,
          ),
        );
      }
    } finally {
      if (identical(_loadReceipts, delivered)) {
        _loadReceipts = null;
      }
    }
  }

  /// The study queue saved on this phone, with what waits to be sent on top.
  /// Null when nothing is saved, or when a newer load took over.
  Future<
    ({
      SavedSnapshot snapshot,
      List<Map<String, dynamic>> pending,
      List<ReviewCard> queue,
      CatchUpView catchUp,
    })?
  >
  _savedSession(int loadToken) async {
    while (true) {
      await _undoSettled();
      final undone = _undone;
      // If delivery drains a rating between these reads, its schedule is
      // still present in this overlay. The reverse order could expose a
      // pre-Undo copy just as the rating stopped covering it.
      final pending = await store.outbox();
      if (loadToken != _loadSequence) return null;
      final snapshot = await store.loadSnapshot(deckId: _state.deckFilter);
      if (loadToken != _loadSequence || snapshot == null) return null;
      final automaticDeckIds = automaticReviewDeckIds(snapshot.decks);
      _automaticDeckIds = automaticDeckIds;
      final queue = _sessionCards(
        _applyPendingSchedules(
          _queueForSelectedStream(
            snapshot.queue,
            deckId: _state.deckFilter,
            automaticDeckIds: automaticDeckIds,
          ),
          pending,
        ),
      );
      final catchUp = await _buildCurrentCatchUpView(
        queue,
        const [],
        clearWhenEmpty: false,
        canWrite: () => loadToken == _loadSequence,
      );
      if (loadToken != _loadSequence) return null;
      if (_undoCameIn(undone)) continue;
      return (
        snapshot: snapshot,
        pending: pending,
        queue: queue,
        catchUp: catchUp,
      );
    }
  }

  /// A new queue starts a fresh session: it drops the old one's exclusions
  /// and moves what can still be undone from its old place to the front.
  /// Returns what to show.
  List<ReviewCard> _replaceQueue(List<ReviewCard> queue, CatchUpView catchUp) {
    _aheadSession = false;
    _queueSession++;
    _catchUpSourceQueue = queue;
    _ratedCatchUpCardIds.clear();
    _refreshCatchUpUndo(queue, catchUp);
    final shown = _presentedQueue(queue, catchUp);
    final returned = _returned;
    if (returned == null ||
        !identical(returned, _state.current) ||
        _hiddenCardIds.contains(returned.id) ||
        (_steps[returned.id]?.due?.isAfter(clock()) ?? false)) {
      return shown;
    }
    final front = queue.firstWhere(
      (card) => card.id == returned.id,
      orElse: () => returned,
    );
    _returned = front;
    return [
      front,
      for (final card in shown)
        if (card.id != front.id) card,
    ];
  }

  /// A load that still owns the screen found the signed-in account's local
  /// scope inactive, so it cannot read or write that account's queue. Clear
  /// the spinner and, unless a sign-out is releasing that scope on purpose,
  /// offer Retry, which re-runs the account setup.
  void _settleLoadWithoutAccountScope() {
    final ownerId = api.currentUser?.id;
    final signingOut =
        _signOutAttempt?.sessionGeneration == _sessionSetupGeneration;
    final unprepared =
        ownerId != null &&
        !signingOut &&
        !_flushStillOwnsSession(ownerId, store.activeOwnerScope);
    if (unprepared) {
      _failedSessionSetup = (
        ownerId: ownerId,
        generation: _sessionSetupGeneration,
      );
    }
    _set(
      _state.copyWith(
        loading: false,
        error: unprepared ? _accountSetupError : _state.error,
      ),
    );
  }

  /// Whether a failed load was answered by Recall's server (permission/RLS,
  /// 5xx, missing function, rejected session) rather than unreachable. Any
  /// other failure, including socket, DNS and timeout errors, keeps the
  /// offline treatment.
  static bool _isServerError(Object error) =>
      error is PostgrestException || error is AuthApiException;

  // A slow due query can echo the exact pre-rating row, or the committed
  // schedule even though it is not due yet. Only trust this load's receipt
  // for the same question we actually showed. A changed schedule, revision
  // or replacement belongs to the server. Never synthesize an omitted card.
  ReviewCard? _afterFlush(ReviewCard card, Map<String, dynamic> receipt) {
    final original = _ratedCards[card.id];
    if (original == null ||
        original.guid != card.guid ||
        receipt['guid'] != card.guid ||
        original.deckId != card.deckId ||
        original.front != card.front ||
        original.back != card.back ||
        original.hasLatex != card.hasLatex ||
        original.latexSvg != card.latexSvg ||
        original.tags != card.tags ||
        card.contentRevalidationPending) {
      return card;
    }
    final reviewed = DateTime.tryParse('${receipt['last_review']}');
    final due = DateTime.tryParse('${receipt['due']}');
    if (reviewed == null || due == null) return card;
    final echo =
        card.lastReview == reviewed &&
        card.due == due &&
        card.state == receipt['state'];
    final stale =
        (card.lastReview?.isBefore(reviewed) ?? true) &&
        card.lastReview == original.lastReview &&
        card.due == original.due &&
        card.state == original.state &&
        card.stability == original.stability &&
        card.difficulty == original.difficulty &&
        card.reps == original.reps &&
        card.lapses == original.lapses;
    if (!echo && !stale) return card;
    if (receipt['state'] == 1 || receipt['state'] == 3) {
      return echo ? card : _scheduledCard(card, receipt);
    }
    return due.isAfter(clock()) ? null : card;
  }

  // Overlay pending schedules by card ID unless a later review won.
  List<ReviewCard> _applyPendingSchedules(
    List<ReviewCard> cards,
    List<Map<String, dynamic>> pending, {
    List<Map<String, dynamic>> flushed = const [],
  }) {
    final receipts = {for (final entry in flushed) entry['card_id']: entry};
    final latest = {for (final entry in pending) entry['card_id']: entry};
    final visible = <ReviewCard>[];
    final hidden = _hiddenCardIds;
    for (final card in cards) {
      if (hidden.contains(card.id)) continue;
      final entry = latest[card.id];
      if (entry == null) {
        final receipt = receipts[card.id];
        final eligible = receipt == null ? card : _afterFlush(card, receipt);
        if (eligible != null) visible.add(eligible);
        continue;
      }
      final reviewed = DateTime.tryParse('${entry['last_review']}');
      if (reviewed == null || card.guid != entry['guid']) continue;
      final pendingStep = entry['state'] == 1 || entry['state'] == 3;
      if (card.lastReview?.isAfter(reviewed) ?? false) {
        _steps.remove(card.id);
        if (card.isTimedStep ||
            (pendingStep && !(card.due?.isAfter(clock()) ?? false))) {
          visible.add(card);
        }
      } else if (pendingStep && DateTime.tryParse('${entry['due']}') != null) {
        // Only Again and Hard can reconstruct a retry from a stale copy.
        // Other pending reviews still block the original question.
        if (entry['rating'] == Rating.again.value ||
            entry['rating'] == Rating.hard.value ||
            (card.isTimedStep && card.lastReview == reviewed)) {
          visible.add(_scheduledCard(card, entry));
        }
      }
    }
    return visible;
  }

  List<ReviewCard> _withoutPendingReviews(
    List<ReviewCard> queue,
    List<Map<String, dynamic>> pending,
  ) {
    final pendingCardIds = pending
        .map((entry) => entry['card_id'])
        .whereType<num>()
        .map((id) => id.toInt())
        .toSet();
    final hidden = _hiddenCardIds;
    if (pendingCardIds.isEmpty && hidden.isEmpty) return queue;
    return [
      for (final card in queue)
        if (!pendingCardIds.contains(card.id) && !hidden.contains(card.id))
          card,
    ];
  }

  List<ReviewCard> _queueForSelectedStream(
    List<ReviewCard> queue, {
    required int? deckId,
    required Set<int> automaticDeckIds,
  }) => [
    for (final card in queue)
      if (deckId != null
          ? card.deckId == deckId
          : automaticDeckIds.contains(card.deckId))
        card,
  ];

  /// One read serves both the catch-up threshold (the recent window) and the
  /// reminder's review-activity signal (the last two days), which used to be
  /// two separate review-log round-trips on every load.
  Future<_RecentReviews> _fetchRecentReviews() async {
    // Mirror the server-side window RecallApi.fetchReviewLog(days: 2) applied.
    final activitySince = clock().toUtc().subtract(
      const Duration(days: _reviewActivityDays),
    );
    try {
      final reviews = await api.fetchReviewLog(days: BacklogCatchUp.recentDays);
      return (
        reviews: reviews,
        activity: _reviewActivity(reviews, activitySince),
      );
    } catch (_) {
      // Recent activity only tunes the offer threshold. A stats/history
      // outage must never turn a healthy study queue into an offline screen.
      // Reminder eligibility fails closed when activity is unavailable, and a
      // later foreground refresh retries.
      debugPrint('Recall: catch-up activity unavailable (non-fatal)');
      return (
        reviews: const <ReviewLogEntry>[],
        activity: (available: false, latest: null),
      );
    }
  }

  Future<CatchUpView> _buildCurrentCatchUpView(
    List<ReviewCard> queue,
    List<ReviewLogEntry> recentReviews, {
    bool clearWhenEmpty = true,
    required bool Function() canWrite,
  }) async {
    while (canWrite()) {
      final revision = _catchUpProgressRevision;
      final view = await _buildCatchUpView(
        queue,
        recentReviews,
        clearWhenEmpty: clearWhenEmpty,
        canWrite: () => canWrite() && revision == _catchUpProgressRevision,
      );
      if (!canWrite() || revision == _catchUpProgressRevision) return view;
    }
    return _state.catchUp;
  }

  Future<CatchUpView> _buildCatchUpView(
    List<ReviewCard> queue,
    List<ReviewLogEntry> recentReviews, {
    required bool clearWhenEmpty,
    required bool Function() canWrite,
  }) async {
    final now = clock();
    final rawLocal = await store.loadCatchUpState();
    if (!canWrite()) return _state.catchUp;
    var local = BacklogCatchUp.normalizeLocalState(rawLocal, now);
    final dueCount = queue.where(_countsTowardsGlobalDue).length;
    final ratingProgress = _catchUpRatingProgress;
    if (dueCount > 0 &&
        ratingProgress != null &&
        ratingProgress.loadToken == _loadSequence &&
        ratingProgress.ownerScope == store.activeOwnerScope &&
        ratingProgress.state.mode == CatchUpMode.active &&
        local.mode != CatchUpMode.dismissed) {
      local = BacklogCatchUp.normalizeLocalState(
        ratingProgress.state.copyWith(deckStream: local.deckStream),
        now,
      );
    }
    // Only a stream that includes the episode's backlog can end it. An empty
    // or small deck opened meanwhile must not reset the shared daily progress.
    final mayEndEpisode = local.endsFrom(
      CatchUpLocalState.streamFor(_state.deckFilter),
    );
    if (local != rawLocal) {
      await _saveCatchUpStateQuietly(local, canWrite: canWrite);
      if (!canWrite()) return _state.catchUp;
    }

    final recentAverage = BacklogCatchUp.recentDailyAverage(
      recentReviews,
      now: now,
    );
    final threshold = BacklogCatchUp.thresholdForAverage(recentAverage);

    if (dueCount == 0 && clearWhenEmpty) {
      if (local.mode != CatchUpMode.none && mayEndEpisode) {
        await _saveCatchUpStateQuietly(
          CatchUpLocalState.none,
          canWrite: canWrite,
        );
      }
      return _bindCatchUpViewDay(
        CatchUpView(
          dueCount: 0,
          threshold: threshold,
          recentDailyAverage: recentAverage,
          completedToday: 0,
        ),
        now,
      );
    }

    if (dueCount == 0) {
      return _bindCatchUpViewDay(
        CatchUpView(
          mode: local.mode,
          dueCount: 0,
          threshold: threshold,
          recentDailyAverage: recentAverage,
          completedToday: local.completedToday,
        ),
        now,
      );
    }

    var mode = local.mode;
    if (mode == CatchUpMode.none && dueCount > threshold) {
      mode = CatchUpMode.active;
      await _saveCatchUpStateQuietly(
        local.copyWith(
          mode: mode,
          deckStream: CatchUpLocalState.streamFor(_state.deckFilter),
        ),
        canWrite: canWrite,
      );
      if (!canWrite()) return _state.catchUp;
    }
    // A dismissed backlog is one episode. Once it falls below the offer
    // threshold, forget the dismissal so a later large backlog can ask again.
    if (mode == CatchUpMode.dismissed && dueCount <= threshold) {
      mode = CatchUpMode.none;
      if (mayEndEpisode) {
        await _saveCatchUpStateQuietly(
          CatchUpLocalState(mode: mode, dayKey: local.dayKey),
          canWrite: canWrite,
        );
      }
    }

    return _bindCatchUpViewDay(
      CatchUpView(
        mode: mode,
        dueCount: dueCount,
        threshold: threshold,
        recentDailyAverage: recentAverage,
        completedToday: local.completedToday,
        upcomingDue: _upcomingDueAfter(now),
      ),
      now,
    );
  }

  List<ReviewCard> _presentedQueue(
    List<ReviewCard> source,
    CatchUpView catchUp,
  ) {
    final revalidations = [
      for (final card in source)
        if (card.contentRevalidationPending) card,
    ];
    final ordinary = [
      for (final card in source)
        if (!card.contentRevalidationPending) card,
    ];
    if (!catchUp.isActive) return [...revalidations, ...ordinary];
    // Show a small selected deck in full while keeping the shared plan
    // active so its ratings and Undo still update today's progress.
    if (!catchUp.capsQueue(_state.deckFilter)) {
      return [
        ...revalidations,
        ...BacklogCatchUp.orderDue(ordinary, engine, now: clock()),
      ];
    }
    // New cards stay behind the existing due-card gate while a catch-up plan
    // is active; no new-card limit or server query is changed.
    return [
      ...revalidations,
      ...BacklogCatchUp.takeDueForToday(
        ordinary,
        engine,
        now: clock(),
        completedToday: catchUp.completedToday,
      ),
    ];
  }

  Future<void> _saveCatchUpStateQuietly(
    CatchUpLocalState state, {
    String? ownerScope,
    bool Function()? canWrite,
  }) async {
    try {
      await store.saveCatchUpState(
        state,
        ownerScope: ownerScope,
        canWrite: canWrite,
      );
    } catch (_) {
      debugPrint('Recall: catch-up progress save failed (non-fatal)');
    }
  }

  DateTime? _latestPendingReviewAt(Iterable<Map<String, dynamic>> pending) {
    DateTime? latest;
    for (final entry in pending) {
      final raw = entry['last_review'];
      if (raw is! String) continue;
      final at = DateTime.tryParse(raw);
      if (at == null || (latest != null && !at.isAfter(latest))) continue;
      latest = at;
    }
    return latest;
  }

  DateTime? _latestReviewAt(
    DateTime? first, [
    DateTime? second,
    DateTime? third,
  ]) {
    DateTime? latest;
    for (final candidate in [first, second, third]) {
      if (candidate == null || (latest != null && !candidate.isAfter(latest))) {
        continue;
      }
      latest = candidate;
    }
    return latest;
  }

  Future<void> _saveSnapshotQuietly({
    int? changedCardId,
    required int loadToken,
    required List<DeckRow> decks,
    required List<ReviewCard> queue,
    required int? globalDueCount,
    required DateTime? globalDueUpdatedAt,
  }) async {
    try {
      if (loadToken != _loadSequence) return;
      final deck = _state.deckFilter;
      final owner = store.activeOwnerScope;
      final generation = _sessionSetupGeneration;
      final saved = _savedQueue(
        changedCardId: changedCardId,
        decks: decks,
        queue: queue,
        steps: _steps,
        globalDueCount: globalDueCount,
        globalDueUpdatedAt: globalDueUpdatedAt,
      );
      await store.saveSnapshot(
        changedCardIds: saved.changedCardIds,
        decks: saved.decks,
        queue: saved.queue,
        deckId: saved.deckId,
        globalDueCount: saved.globalDueCount,
        globalDueUpdatedAt: saved.globalDueUpdatedAt,
        // A deck switch can supersede a fetch, but the rating already
        // committed to this account still belongs in the shared cache.
        canWrite: () =>
            loadToken == _loadSequence ||
            (changedCardId != null &&
                deck != _state.deckFilter &&
                generation == _sessionSetupGeneration &&
                owner == store.activeOwnerScope),
      );
    } catch (_) {
      debugPrint('Recall: snapshot save failed (non-fatal)');
    }
  }

  SavedQueue _savedQueue({
    String? countRestoredBy,
    required int? changedCardId,
    required List<DeckRow> decks,
    required List<ReviewCard> queue,
    required Map<int, ReviewCard> steps,
    required int? globalDueCount,
    required DateTime? globalDueUpdatedAt,
  }) => (
    // A catch-up choice can finish a pending rating before its original
    // handler resumes. Include those committed changes and every retry.
    changedCardIds: changedCardId == null
        ? null
        : {..._ratedCatchUpCardIds, ...steps.keys, changedCardId},
    decks: decks,
    queue: [
      for (final card in queue)
        if (!steps.containsKey(card.id)) card,
      ...steps.values,
    ],
    deckId: _state.deckFilter,
    countRestoredBy: countRestoredBy,
    globalDueCount: globalDueCount,
    globalDueUpdatedAt: globalDueUpdatedAt,
  );

  /// The server aggregate still counts a card whose review waits in the
  /// outbox, while Study already hides it. Subtract each such card once, like
  /// `DeckCountSnapshot.subtract`, but only when this load proves the server
  /// has none of its queued reviews: each one is a unique never-sent review,
  /// or the server copy in this same fetch predates it (newest review wins).
  /// A review that may already have landed stays counted: server truth.
  int _globalDueWithoutUnappliedReviews(
    ({int count, DateTime updatedAt}) fetched,
    List<Map<String, dynamic>> pending,
    List<ReviewCard> serverQueue,
  ) {
    if (pending.isEmpty) return fetched.count;
    final uniqueIds = LocalReviewStore.uniqueDeliveryIds(
      pending,
      legacyReviews: true,
    );
    final serverCopies = {for (final card in serverQueue) card.id: card};
    final first = <int, Map<String, dynamic>>{};
    final uncertain = <int>{};
    for (final entry in pending) {
      final cardId = entry['card_id'];
      if (cardId is! int) continue;
      first.putIfAbsent(cardId, () => entry);
      if (entry['delivery_attempted'] == false &&
          uniqueIds.contains(LocalReviewStore.reviewDeliveryId(entry))) {
        continue;
      }
      final rawReviewedAt = entry['last_review'];
      final reviewedAt = rawReviewedAt is String
          ? DateTime.tryParse(rawReviewedAt)
          : null;
      final server = serverCopies[cardId];
      final serverLastReview = server?.lastReview;
      final provenUnapplied =
          server != null &&
          reviewedAt != null &&
          (serverLastReview == null || serverLastReview.isBefore(reviewedAt));
      if (!provenUnapplied) uncertain.add(cardId);
    }
    var count = fetched.count;
    for (final MapEntry(key: cardId, value: entry) in first.entries) {
      if (uncertain.contains(cardId)) continue;
      // The server copy is exactly what the aggregate counted; otherwise use
      // the bucket the review recorded locally (legacy entries have none).
      final server = serverCopies[cardId];
      final rawDue = entry['previous_due'];
      final deckId = server?.deckId ?? entry['deck_id'];
      final state = server?.state ?? entry['previous_state'];
      final due = server != null
          ? server.due
          : rawDue is String
          ? DateTime.tryParse(rawDue)
          : null;
      if (_automaticDeckIds.contains(deckId) &&
          state is int &&
          state != 0 &&
          due != null &&
          !due.isAfter(fetched.updatedAt)) {
        count--;
      }
    }
    return count < 0 ? 0 : count;
  }

  /// Best effort: a failure or a slow read leaves the finish date counting
  /// only the cards already waiting, as before. Read while a plan is running
  /// (its line shows at any size) or when the backlog is big enough to start
  /// one. Never throws.
  Future<void> _refreshUpcomingDue({
    required Future<List<DeckRow>> decks,
    required Future<({int count, DateTime updatedAt})?> globalDue,
    required Future<void> hidden,
  }) async {
    // The API session changes before the store claims a new owner, so the
    // session generation, not the owner scope, proves the read is still ours.
    final generation = _sessionSetupGeneration;
    final ownerScope = store.activeOwnerScope;
    final dayKey = BacklogCatchUp.dayKey(clock());
    var timedOut = false;
    try {
      final cached = _upcomingDue;
      if (cached != null &&
          cached.ownerScope == ownerScope &&
          cached.dayKey == dayKey) {
        return;
      }
      final dueCount = (await globalDue)?.count;
      if ((dueCount == null || dueCount <= BacklogCatchUp.thresholdFloor) &&
          (await store.loadCatchUpState()).mode != CatchUpMode.active) {
        return;
      }
      final automaticDeckIds = automaticReviewDeckIds(await decks);
      await hidden;
      if (generation != _sessionSetupGeneration) return;
      final dates = await api
          .fetchDeckDueDates(
            includedDeckIds: automaticDeckIds,
            excludeCardIds: _hiddenCardIds,
            stopped: () =>
                timedOut || _disposed || generation != _sessionSetupGeneration,
          )
          .timeout(
            const Duration(seconds: 4),
            onTimeout: () {
              timedOut = true; // stops the paging, not just the wait
              throw TimeoutException('upcoming due dates');
            },
          );
      if (generation != _sessionSetupGeneration ||
          store.activeOwnerScope != ownerScope) {
        return;
      }
      _upcomingDue = (
        ownerScope: ownerScope,
        dayKey: dayKey,
        due: List.unmodifiable(dates),
      );
    } catch (_) {
      debugPrint('Recall: upcoming due dates unavailable (non-fatal)');
    }
  }

  /// The read finished after [loadToken] published its catch-up view: update
  /// only that view's estimate, and only while the load and session that
  /// started it are still current.
  void _showUpcomingDue(int loadToken, int generation) {
    if (loadToken != _loadSequence || generation != _sessionSetupGeneration) {
      return;
    }
    final view = _state.catchUp;
    if (view.dueCount == 0) return;
    final upcoming = _upcomingDueAfter(clock());
    if (listEquals(view.upcomingDue, upcoming)) return;
    final next = view.copyWith(upcomingDue: upcoming);
    final day = _catchUpViewDays[view];
    if (day != null) _catchUpViewDays[next] = day;
    _set(_state.copyWith(catchUp: next));
  }

  /// Today's read only, and with a deck selected only that deck's cards, as
  /// the pile it is added to.
  List<DateTime> _upcomingDueAfter(DateTime now) {
    final cached = _upcomingDue;
    if (cached == null ||
        cached.ownerScope != store.activeOwnerScope ||
        cached.dayKey != BacklogCatchUp.dayKey(now)) {
      return const [];
    }
    final deckId = _state.deckFilter;
    return [
      for (final card in cached.due)
        if ((deckId == null || card.deckId == deckId) && card.due.isAfter(now))
          card.due,
    ];
  }

  /// Widget metadata is useful but optional: an unavailable aggregate RPC
  /// must never turn a healthy study queue into an offline/error screen.
  Future<({int count, DateTime updatedAt})?> _fetchGlobalDueSnapshot(
    Set<int> automaticDeckIds,
  ) async {
    try {
      final deckCounts = await api.fetchDeckCounts();
      return (
        count: deckCounts.entries.fold<int>(
          0,
          (total, entry) =>
              total +
              (automaticDeckIds.contains(entry.key) ? entry.value.due : 0),
        ),
        updatedAt: clock().toUtc(),
      );
    } catch (_) {
      debugPrint('Recall: widget due count unavailable (non-fatal)');
      return null;
    }
  }

  /// Review activity is a safe aggregate signal: only the most recent review
  /// timestamp crosses into reminder state, never card content or private text.
  /// A two-day window covers every local calendar day even around UTC offsets
  /// and daylight-saving transitions; the API returns local timestamps for the
  /// day comparison performed by the reminder controller.
  static const int _reviewActivityDays = 2;

  ReviewActivitySnapshot _reviewActivity(
    List<ReviewLogEntry> reviews,
    DateTime since,
  ) {
    DateTime? latest;
    for (final review in reviews) {
      if (review.at.isBefore(since)) continue;
      if (latest == null || review.at.isAfter(latest)) latest = review.at;
    }
    return (available: true, latest: latest?.toLocal());
  }

  Future<void> _refreshFsrsSettings(int loadToken) async {
    try {
      final settings = await api.fetchFsrsSettings();
      if (loadToken != _loadSequence) return;
      if (settings != null) {
        engine.configure(settings);
      } else {
        engine.resetToDefaults();
      }
    } catch (_) {
      if (loadToken != _loadSequence) return;
      engine.resetToDefaults();
      debugPrint('Recall: FSRS settings unavailable, using defaults');
    }
    // Stored study prefs are the source of truth for desired retention; the
    // fsrs_params retention above only fills in when the user hasn't set one.
    if (loadToken != _loadSequence) return;
    final p = prefs;
    if (p != null && p.hasStoredPrefs) {
      engine.setDesiredRetention(p.value.desiredRetention);
      _appliedPrefs = p.value;
    }
    refreshRatingPreview();
  }

  /// Retry/reload uses the startup recovery path: a corrupt outbox shows the
  /// same recovery message instead of escaping from the button's callback.
  Future<void> refresh() => _loadSafely(deckId: _state.deckFilter);

  ({int token, Future<void> future})? _foregroundDailyRefresh;

  /// Foreground history must refresh even while a card is active or the due
  /// aggregate is fresh. Only a stale, idle queue needs a complete reload.
  Future<void> refreshIfIdle({Duration maxAge = const Duration(minutes: 15)}) {
    if (_state.loading || api.currentUser == null) {
      return Future<void>.value();
    }
    final updatedAt = _state.globalDueUpdatedAt;
    if (_state.current == null &&
        _heldReviewIds.isEmpty &&
        (updatedAt == null ||
            clock().toUtc().difference(updatedAt) >= maxAge)) {
      return _loadSafely(deckId: _state.deckFilter);
    }
    final token = _loadSequence;
    final running = _foregroundDailyRefresh;
    if (running != null && running.token == token) return running.future;
    final ownerId = api.currentUser!.id;
    final generation = _sessionSetupGeneration;
    final task = () async {
      try {
        final reviews = await api.fetchReviewLog(days: _reviewActivityDays);
        if (token != _loadSequence ||
            generation != _sessionSetupGeneration ||
            ownerId != api.currentUser?.id ||
            _disposed) {
          return;
        }
        await _refreshDailyEvents(loadToken: token, cloud: reviews);
      } catch (_) {
        // An offline/history failure retains the durable count and active card.
        debugPrint('Recall: foreground review history unavailable');
      }
    }();
    late final Future<void> completed;
    completed = task.whenComplete(() {
      if (identical(_foregroundDailyRefresh?.future, completed)) {
        _foregroundDailyRefresh = null;
      }
    });
    _foregroundDailyRefresh = (token: token, future: completed);
    return completed;
  }

  /// Deck switching also uses the recovery path, so a corrupt outbox shows the
  /// recovery message instead of escaping from the deck picker.
  Future<void> selectDeck(int? deckId) =>
      _loadSafely(deckId: deckId, keepReviewed: false);

  /// Opt into the currently offered catch-up episode. This only changes the
  /// local presentation list; it does not reload, reschedule, or write a card.
  Future<void> startCatchUp() => _chooseCatchUpMode(CatchUpMode.active);

  /// Dismiss the current offer and keep the ordinary due-date queue for this
  /// backlog episode. The dismissal is local and expires once the backlog is
  /// no longer above its threshold.
  Future<void> showAll() => _chooseCatchUpMode(CatchUpMode.dismissed);

  Future<void> _chooseCatchUpMode(CatchUpMode mode) async {
    if (_undoInFlight) await _undoSettled();
    final undone = _undone;
    final allowed = mode == CatchUpMode.active
        ? _state.catchUp.isEligible && !_state.catchUp.isActive
        : _state.catchUp.shouldOffer || _state.catchUp.isActive;
    if (!allowed) return;

    final loadToken = _loadSequence;
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final sessionGeneration = _sessionSetupGeneration;
    bool stillCurrent() =>
        loadToken == _loadSequence &&
        sessionGeneration == _sessionSetupGeneration &&
        _flushStillOwnsSession(ownerId, ownerScope);
    final now = clock();
    final current = BacklogCatchUp.normalizeLocalState(
      await store.loadCatchUpState(),
      now,
    );
    if (!stillCurrent()) return;
    final nextLocal = current.copyWith(
      mode: mode,
      dayKey: BacklogCatchUp.dayKey(now),
      deckStream: CatchUpLocalState.streamFor(_state.deckFilter),
    );
    await store.saveCatchUpState(
      nextLocal,
      ownerScope: ownerScope,
      canWrite: stillCurrent,
    );
    if (!stillCurrent()) return;

    // Re-read the pending set before rebuilding the display list. A rating may
    // have landed while the offer was visible; the outbox filter remains the
    // same safety boundary as every normal load.
    final pending = await store.outbox(ownerScope: ownerScope);
    if (!stillCurrent()) return;
    // An Undo changed what this choice was made from; make it again.
    if (_undoCameIn(undone)) return _chooseCatchUpMode(mode);
    // This choice cancels any rating still awaiting optional remediation or
    // progress persistence. Consume its durable review here too, before that
    // producer can return without updating the source or session exclusions.
    final pendingRatings = {
      for (final entry in pending)
        if (entry['card_id'] is num) (entry['card_id'] as num).toInt(): entry,
    };
    _ratedCatchUpCardIds.addAll(pendingRatings.keys);
    for (final card in _catchUpSourceQueue) {
      final entry = pendingRatings[card.id];
      if (entry != null) _rememberStep(card, entry);
    }
    _catchUpSourceQueue = [
      for (final card in _catchUpSourceQueue)
        if (!pendingRatings.containsKey(card.id)) card,
    ];
    final hidden = _hiddenCardIds;
    final source = [
      for (final card in _withoutPendingReviews(_catchUpSourceQueue, pending))
        if (!_ratedCatchUpCardIds.contains(card.id) &&
            !hidden.contains(card.id))
          card,
    ];
    final view = _bindCatchUpViewDay(
      _state.catchUp.copyWith(
        mode: mode,
        dueCount: source.where(_countsTowardsGlobalDue).length,
        completedToday: nextLocal.completedToday,
      ),
      now,
    );
    _catchUpRatingProgress = null;
    _catchUpProgressRevision++;
    _interactionGeneration++;
    _queueSession++;
    _undoHistory.clear();
    _hideUndo = null;
    // A local choice proves nothing about the network: keep offline (and its
    // server-error label), or the next rating is sent into a dead connection
    // and loses its Undo. Only a delivery or a successful load clears it.
    _set(
      _state.copyWith(
        loading: false,
        error: null,
        queue: mode == CatchUpMode.active
            ? _presentedQueue(source, view)
            : source,
        index: 0,
        showBack: false,
        catchUp: view,
        aheadExhausted: false,
      ),
    );
  }

  // A finished plan should not immediately offer the ordinary ahead batch.
  bool get finishedCatchUp =>
      _catchUpRatingProgress?.loadToken == _loadSequence &&
      _state.catchUp.dueCount == 0;

  /// Slice the already outbox-filtered source synchronously. Ratings prune
  /// it before advancing the index, even offline. Never refetch stale rows.
  void continueCatchUp(CatchUpView plan) {
    final context = _catchUpViewDays[plan];
    if (!_state.isDone ||
        !identical(plan, _state.catchUp) ||
        !plan.isActive ||
        _rateInFlight ||
        _undoInFlight ||
        _signOutAttempt != null ||
        context == null ||
        context.loadToken != _loadSequence ||
        !_flushStillOwnsSession(api.currentUser?.id, context.ownerScope)) {
      return;
    }
    final waiting = _catchUpSourceQueue
        .where(
          (card) =>
              !_ratedCatchUpCardIds.contains(card.id) &&
              !_hiddenCardIds.contains(card.id) &&
              _countsTowardsGlobalDue(card),
        )
        .toList();
    final batch = BacklogCatchUp.takeDueForToday(
      waiting,
      engine,
      now: clock(),
      completedToday: 0,
    );
    _interactionGeneration++;
    _queueSession++;
    // Undo positions refer to the previous slice, as in keepGoing().
    _undoHistory.clear();
    _hideUndo = null;
    final next = plan.copyWith(dueCount: waiting.length);
    _catchUpViewDays[next] = context;
    _set(
      _state.copyWith(queue: batch, index: 0, showBack: false, catchUp: next),
    );
  }

  /// "Keep going" after the daily queue: load a bonus batch of cards due
  /// within the next 24 hours (excluding future learning steps), topped
  /// up with unseen new cards.
  /// The session counter keeps running; each finished batch lands back on
  /// the done screen, where the button stays until a fetch comes back empty.
  ///
  /// Cloud-only by design: the ratings just made must be on the server before
  /// fetching, or the batch would re-serve those cards with their pre-rating
  /// scheduling. Only resulting timed steps join the daily snapshot. The
  /// bonus selection itself is never persisted.
  Future<void> keepGoing() async {
    // No auth guard (load() has none either): the button only renders on the
    // done screen, which a signed-out session never reaches.
    if (_state.loading || _undoInFlight) return;
    // A catch-up plan is the daily cap. Do not let the ordinary bonus batch
    // bypass it with cards due later or new cards.
    if (_state.catchUp.isActive) return;
    final loadToken = ++_loadSequence;
    _undoHistory
        .clear(); // the finished queue's positions stop meaning anything
    _hideUndo = null;
    _queueSession++;
    _set(_state.copyWith(loading: true, error: null));

    try {
      await _flushOutbox();
      if (loadToken != _loadSequence) return;
      final queued = await store.outbox();
      final parked = _parkedReviews[store.activeOwnerScope] ?? const {};
      if (queued.any(
        (entry) => !parked.contains(LocalReviewStore.reviewDeliveryId(entry)),
      )) {
        // Undelivered ratings — offline. Stay on the done screen; it explains
        // that bonus cards need a connection. Refused reviews cannot block it.
        if (loadToken != _loadSequence) return;
        _set(_state.copyWith(loading: false, offline: true));
        return;
      }

      final available = _withoutPendingReviews(
        await api.fetchAheadQueue(
          deckId: _state.deckFilter,
          includedDeckIds: _state.deckFilter == null ? _automaticDeckIds : null,
          order: _activePrefs.newOrder,
          excludeCardIds: _hiddenCardIds,
        ),
        queued,
      );
      if (loadToken != _loadSequence) return;
      final queue = _sessionCards(available);
      _aheadSession = true;
      _set(
        _state.copyWith(
          loading: false,
          error: null,
          offline: false,
          queue: queue,
          index: 0,
          showBack: false,
          aheadExhausted: queue.isEmpty,
        ),
      );
    } catch (error) {
      debugPrint('Recall: keep-going fetch failed (offline?)');
      if (loadToken != _loadSequence) return;
      _set(
        _state.copyWith(
          loading: false,
          offline: true,
          serverError: _isServerError(error),
        ),
      );
    }
  }

  /// Local storage can fail before a sender reaches its transport catch.
  /// Fire-and-forget work must retain its outbox without escaping as an
  /// unhandled error. Awaited sync callers still receive failures for retry.
  void _syncInBackground(Future<void> task) {
    unawaited(
      task.catchError((Object _) {
        debugPrint('Recall: background sync deferred');
      }),
    );
  }

  /// Flush queued reviews AND queued flags without reloading the queue — safe
  /// on foreground/app-resume. The two loops run concurrently and each swallows
  /// its own failures, so a stuck flag flush can never delay the review flush.
  Future<void> syncPending({bool preserveUndo = false}) =>
      _runWithDueChange(() => _syncPending(preserveUndo: preserveUndo));

  Future<void> _syncPending({required bool preserveUndo}) => Future.wait<void>([
    _flushOutbox(preserveUndo: preserveUndo),
    // The web timer and Android's reconnect are single-flight on this call,
    // so a hung flag send must not stop them retrying reviews.
    _flushFlagOutboxBounded(),
    // Keep the preference transport serialized even after we stop waiting.
    // It must not hold Android reconnect or browser sync occupied forever.
    if (prefs != null)
      prefs!.syncOwner().timeout(reviewSendTimeout, onTimeout: () {}),
  ]);

  /// Flush durable study actions and summarize the result for iOS background
  /// fetch. A failed network attempt leaves every undelivered entry in place.
  Future<BackgroundSyncReport> syncPendingInBackground() async {
    final ownerScope = store.activeOwnerScope;
    if (ownerScope == null) {
      return const BackgroundSyncReport(attempted: 0, delivered: 0, pending: 0);
    }
    final beforeReviews = (await store.outbox(ownerScope: ownerScope)).length;
    final beforeFlags = (await store.flagOutbox(ownerScope: ownerScope)).length;
    final attempted = beforeReviews + beforeFlags;
    await syncPending(preserveUndo: true);
    final pending =
        (await store.outbox(ownerScope: ownerScope)).length +
        (await store.flagOutbox(ownerScope: ownerScope)).length;
    return BackgroundSyncReport(
      attempted: attempted,
      delivered: (attempted - pending).clamp(0, attempted),
      pending: pending,
    );
  }

  void flip() {
    if (_state.current != null && !_state.showBack) {
      _interactionGeneration++;
      _set(_state.copyWith(showBack: true));
      haptics.reveal();
    }
  }

  // An interval stays valid for the current card, scheduler configuration
  // and elapsed-day bucket. Sync badge rebuilds reuse the four calculations.
  ReviewCard? _previewForCard;
  Map<Rating, DateTime> _preview = const {};
  DateTime? _previewAt;
  DateTime? _previewExpiresAt;
  Timer? _ratingPreviewTimer;

  DateTime? get previewCurrentAt => _previewAt;

  void _invalidateRatingPreview() {
    _ratingPreviewTimer?.cancel();
    _ratingPreviewTimer = null;
    _previewForCard = null;
    _previewAt = null;
    _previewExpiresAt = null;
    _preview = const {};
  }

  /// Refresh after a foreground resume or a scheduler configuration change.
  void refreshRatingPreview() {
    _invalidateRatingPreview();
    if (_disposed || !hasListeners || !_state.showBack || _state.loading) {
      return;
    }
    previewCurrent();
    notifyListeners();
  }

  Map<Rating, DateTime> previewCurrent() {
    final card = _state.current;
    if (card == null) return const {};
    if (_unconfirmedReview case final retry?
        when retry.cardId == card.id &&
            retry.ownerScope == store.activeOwnerScope) {
      // A retry settles the original rating, so the other choices have no
      // reliable next interval until that save is resolved.
      return const {};
    }
    final at = clock().toUtc();
    final needsPreview =
        !identical(_previewForCard, card) ||
        at.isBefore(_previewAt!) ||
        _previewExpiresAt?.isAfter(at) == false;
    if (needsPreview) {
      _invalidateRatingPreview();
      _previewForCard = card;
      _previewAt = at;
      try {
        _preview = Map.unmodifiable(engine.preview(card, now: at));
      } catch (_) {
        // Incomplete scheduling data can make a preview unavailable. Keep
        // the answer usable and omit the interval instead of guessing.
        _preview = const {};
      }
      final lastReview = card.lastReview;
      if (_preview.isNotEmpty &&
          !card.isNew &&
          (card.stability ?? 0) > 0 &&
          lastReview != null) {
        // FSRS uses whole 24-hour periods since the last review. A
        // future-dated review remains in the same bucket until its first day.
        final elapsedDays = math.max(0, at.difference(lastReview).inDays);
        _previewExpiresAt = lastReview.add(Duration(days: elapsedDays + 1));
      }
    }
    final expiresAt = _previewExpiresAt;
    if (expiresAt != null &&
        _ratingPreviewTimer == null &&
        hasListeners &&
        _state.showBack &&
        !_state.loading) {
      // Round up to the timer resolution so the callback does not spin just
      // before the elapsed-day boundary. A future-dated review can exceed
      // the browser's signed 32-bit timer delay.
      final remainingMicros = expiresAt.difference(at).inMicroseconds;
      final delayMs = math.min((remainingMicros + 999) ~/ 1000, 0x7fffffff);
      _ratingPreviewTimer = Timer(
        Duration(milliseconds: delayMs),
        refreshRatingPreview,
      );
    }
    return _preview;
  }

  Map<Rating, Duration> previewCurrentIntervals() {
    final due = previewCurrent();
    final at = _previewAt;
    if (at == null) return const {};
    return {
      for (final entry in due.entries) entry.key: entry.value.difference(at),
    };
  }

  // --- Elapsed time (time-on-card) ---

  /// Ceiling for elapsed_ms: a walked-away-from card records five minutes,
  /// not an afternoon, so it can't poison the time stats.
  static const int maxElapsedMs = 300000;

  /// The card whose on-screen time is being measured, and since when. Updated
  /// centrally in [_set] whenever a different card's front comes on screen.
  int? _timedCardId;
  DateTime? _cardShownAt;

  ({int loadToken, Future<bool> done})? _ratingSave;
  bool _rateInFlight = false;
  bool get rateInFlight => _rateInFlight;

  /// [presentation] binds a Study tap to the card and exact interval painted
  /// by its button. Other callers can rate without a displayed prediction.
  Future<void> rate(
    Rating rating, {
    ({ReviewCard card, Duration? interval})? presentation,
  }) => _runStudyAction(() => _rate(rating, presentation), changesDue: true);

  Future<void> _rate(
    Rating rating,
    ({ReviewCard card, Duration? interval})? presentation,
  ) async {
    final card = _state.current;
    // Local persistence is intentionally awaited before the UI advances. Lock
    // that window too: two fast taps must never enqueue the same visible card
    // twice while its first durable event id is still being minted.
    if (card == null || !_state.showBack || _undoInFlight || _rateInFlight) {
      return;
    }
    if (presentation != null && !identical(presentation.card, card)) return;

    final tapAt = clock().toUtc();
    final ownerScope = store.activeOwnerScope;
    final unconfirmed = _unconfirmedReview;
    final retry =
        unconfirmed != null &&
            unconfirmed.cardId == card.id &&
            unconfirmed.ownerScope == ownerScope
        ? unconfirmed
        : null;
    // An uncertain save reuses the original tap's id, rating and outcome.
    // It may already be durable. During recovery the buttons omit intervals.
    final ReviewOutcome? outcome;
    try {
      outcome = retry == null ? engine.review(card, rating, now: tapAt) : null;
    } on MissingReviewDifficulty {
      _showFlagNotice(
        'Cannot rate this card. Its scheduling difficulty is missing.',
      );
      return;
    }
    final displayedInterval = presentation?.interval;
    if (displayedInterval != null &&
        outcome?.due.difference(tapAt) != displayedInterval) {
      _invalidateRatingPreview();
      _showFlagNotice(ratingIntervalsChangedNotice);
      return;
    }

    // Build the review before Android can wait for a native producer lease.
    // A wall-clock change or a newly fitted scheduler cannot move this tap.
    final shownAt = _cardShownAt;
    final elapsedMs = shownAt == null
        ? null
        : tapAt.difference(shownAt).inMilliseconds.clamp(0, maxElapsedMs);
    final entry = retry == null
        ? api.reviewEntry(card, outcome!, elapsedMs: elapsedMs)
        : Map<String, dynamic>.from(retry.entry);
    final reviewedAt =
        outcome?.reviewedAt ?? DateTime.parse(entry['last_review'] as String);
    final session = (
      state: _state,
      loadToken: _loadSequence,
      generation: ++_interactionGeneration,
      ownerScope: ownerScope,
      ownerId: api.currentUser?.id,
    );

    final save = Completer<bool>();
    _ratingSave = (loadToken: _loadSequence, done: save.future);
    var saved = false;
    _rateInFlight = true;
    notifyListeners();
    try {
      await _withReviewProducer(
        () => _persistRating(
          card,
          retry?.rating ?? rating,
          reviewedAt,
          entry,
          session,
          retryClientId: retry?.clientId,
        ),
      );
      saved = true;
    } finally {
      _rateInFlight = false;
      _ratingClientId = null;
      _ratingSave = null;
      save.complete(saved);
      if (!_disposed) {
        if (_pruneAfterAction) _removeHiddenQuestions();
        notifyListeners();
      }
    }
  }

  /// The event id of the rating being persisted, which may become [_undo]
  /// once its local commit settles. A flush must not close its Undo window
  /// early by marking it attempted in a batch. Cleared when its own sending
  /// begins.
  Object? _ratingClientId;

  Future<void> _persistRating(
    ReviewCard card,
    Rating rating,
    DateTime reviewedAt,
    Map<String, dynamic> entry,
    _RatingSession tapSession, {
    String? retryClientId,
  }) async {
    var ratingGeneration = tapSession.generation;
    final session = tapSession.state;
    final loadToken = tapSession.loadToken;
    final ownerScope = tapSession.ownerScope;
    final ownerId = tapSession.ownerId;
    bool sessionCurrent() =>
        !_disposed &&
        ownerScope == store.activeOwnerScope &&
        ownerId == api.currentUser?.id &&
        (!store.ownerAware ||
            (ownerId != null && store.isActiveOwner(ownerId))) &&
        ratingGeneration == _interactionGeneration &&
        session.deckFilter == _state.deckFilter;
    bool ratingCurrent() =>
        sessionCurrent() &&
        session.index == _state.index &&
        identical(card, _state.current);
    bool canAppend() => loadToken == _loadSequence && ratingCurrent();

    // The native producer may have waited while the owner or queue changed.
    if (!canAppend()) return;
    final countsTowardsGlobalDue = _countsTowardsGlobalDue(card);
    final remediationNodeIds = entry['lapsed'] == true
        ? ConceptAttribution.nodeTags(card.tags)
        : const <String>[];
    // The queue's card remains the pre-rating scheduling snapshot. Catch-up
    // Undo metadata is captured after enqueue, when a concurrent refresh may
    // have expanded the remaining source.
    final String clientId;
    try {
      clientId = retryClientId ?? await _reviewClientId(card.id, ownerScope);
    } catch (error, stackTrace) {
      // Even if the install ID landed, no rating was appended yet.
      if (ratingCurrent()) _showFlagNotice(saveRefusedNotice);
      _throwNotSaved(error, stackTrace);
    }
    _ratingClientId = clientId;
    // A deck/account change before commit cancels this producer. Recheck in
    // the store lock too, since enqueue can wait behind another local write.
    if (!canAppend()) return;
    // Two jobs, both of which need this id to be unique forever: it is how an
    // undo finds its own entry in the durable outbox, AND the `client_event_id`
    // RecallApi.applyReview sends — so a repeat would make the server discard a
    // genuine review as a replay. See [LocalReviewStore.newEventId].
    entry['client_id'] = clientId;
    if (countsTowardsGlobalDue && (_state.globalDueCount ?? 0) > 0) {
      entry['reduced_global_due'] = true;
    }
    // Reconnect may have sent and drained this uncertain save while the
    // gesture still showed its original card. Re-enqueue only as attempted:
    // a local Undo must never pretend to undo the already-committed review.
    final latestUnconfirmed = _unconfirmedReview;
    if (latestUnconfirmed?.clientId == clientId &&
        latestUnconfirmed?.entry['delivery_attempted'] == true) {
      entry['delivery_attempted'] = true;
    }
    // enqueueReview is local storage (fast, and it must land before the next
    // card so the review can never be lost); it also returns the new pending
    // count so advancing doesn't re-read + re-decode the whole outbox.
    var appendAdmitted = false;
    int pending;
    try {
      pending = await store.enqueueReview(
        entry,
        ownerScope: ownerScope,
        canWrite: () {
          appendAdmitted = canAppend();
          return appendAdmitted;
        },
      );
    } catch (error, stackTrace) {
      final int? saved;
      try {
        saved = await _savedDespite(
          error,
          stackTrace,
          () => store.settleUnknownReview(clientId, ownerScope: ownerScope),
        );
      } on StudyActionUnconfirmedException {
        // It may be stored, so the card stays on its answer and a redo of it
        // reuses this id: the store and server keep at most one copy.
        _unconfirmedReview = (
          cardId: card.id,
          clientId: clientId,
          ownerScope: ownerScope,
          entry: Map<String, dynamic>.unmodifiable(entry),
          rating: rating,
        );
        if (sessionCurrent()) _showFlagNotice(saveUnconfirmedNotice);
        rethrow;
      }
      _confirmedReview(clientId);
      if (saved == null) {
        // Nothing was stored, so the card stays on its answer for a redo,
        // which gets a fresh id and is the only copy that can persist.
        if (sessionCurrent()) _showFlagNotice(saveRefusedNotice);
        _throwNotSaved(error, stackTrace);
      }
      // A thrown write that native truth holds was saved: advance normally.
      pending = saved;
    }
    // A cancelled producer wrote nothing, so a reused id stays unconfirmed.
    if (appendAdmitted) {
      _confirmedReview(clientId);
      onReviewEnqueued?.call();
    }
    // A cancelled producer returns the existing pending count without an
    // append. Once admitted and acknowledged, a same-deck reload must still
    // consume this visible card, even if its fetch fails and retains it.
    // Owner/deck/presentation changes leave the event in its original outbox.
    if (!appendAdmitted || !ratingCurrent()) return;
    // A refresh that started during the native acknowledgement must preserve
    // this committed interaction rather than replace its presentation later.
    ratingGeneration = ++_interactionGeneration;
    final addedSuggestions = <String>[];
    if (remediationNodeIds.isNotEmpty) {
      try {
        final now = clock();
        final existing = await store.remediationQueue(now: now);
        if (!ratingCurrent()) return;
        final queued = await store.enqueueRemediation(
          remediationNodeIds,
          now: now,
          ownerScope: ownerScope,
          canWrite: ratingCurrent,
        );
        if (!ratingCurrent()) return;
        addedSuggestions.addAll(
          queued
              .map((item) => item.nodeId)
              .where(
                (id) =>
                    remediationNodeIds.contains(id) &&
                    !existing.any((item) => item.nodeId == id),
              ),
        );
        _remediationRevision++;
      } catch (_) {
        // The review is durable and must still advance if the disposable
        // cache is unavailable; remediation can be retried by a later lapse.
        debugPrint('Recall: remediation enqueue skipped (non-fatal)');
      }
    }
    final catchUpBefore = await _recordCatchUpReview(
      card,
      countsTowardsGlobalDue: countsTowardsGlobalDue,
      ownerScope: ownerScope,
      canWrite: ratingCurrent,
    );
    if (!ratingCurrent() || catchUpBefore == null) return;
    // Bonus cards themselves stay out of the daily snapshot. Their
    // scheduling results use exactly the same storage as every other step.
    _ratedCatchUpCardIds.add(card.id);
    _ratedCards[card.id] = card;
    _catchUpSourceQueue = [
      for (final sourceCard in _catchUpSourceQueue)
        if (sourceCard.id != card.id) sourceCard,
    ];
    _rememberStep(card, entry);
    // A background refresh within the original load may have expanded the
    // source, so restore the live pre-progress backlog rather than the cache
    // captured before enqueue waited for its native acknowledgement.
    if (_ratingClientId != clientId || entry['delivery_attempted'] == true) {
      _undoHistory.clear(); // its sending began while it was being saved
    } else {
      _undoHistory.add(
        _UndoRecord(
          clientId: clientId,
          addedSuggestions: addedSuggestions,
          card: card,
          index: session.index,
          queueSession: _queueSession,
          catchUp: catchUpBefore.view,
          catchUpStream: catchUpBefore.stream,
          catchUpSourceQueue: catchUpBefore.source,
          previousLastReviewedAt: session.lastReviewedAt,
          previousReviewActivityKnown: session.reviewActivityKnown,
          reducedGlobalDue:
              countsTowardsGlobalDue && (_state.globalDueCount ?? 0) > 0,
          bonus: _aheadSession,
        ),
      );
      if (_undoHistory.length > reviewUndoLimit) _undoHistory.removeAt(0);
    }
    _hideUndo = null;
    _clearFlagNotice();
    if (!ratingCurrent()) return;
    haptics.rating();
    _dailyEventsRevision++;
    _mergeDailyEvents([DailyReviewEvent.fromPending(entry)]);
    final globalDueCount = _state.globalDueCount;
    _set(
      _state.copyWith(
        index: _state.index + 1,
        showBack: false,
        reviewedThisSession: _state.reviewedThisSession + 1,
        lastReviewedAt: _latestReviewAt(_state.lastReviewedAt, reviewedAt),
        reviewActivityKnown: true,
        pendingSync: pending,
        globalDueCount: !countsTowardsGlobalDue || globalDueCount == null
            ? globalDueCount
            : (globalDueCount - 1).clamp(0, globalDueCount),
      ),
    );
    if (!sessionCurrent()) return;
    if (_state.isDone) {
      haptics.completion();
    }
    // Persist the ordinary queue and the latest timed steps together.
    unawaited(
      _saveSnapshotQuietly(
        changedCardId: card.id,
        loadToken: _loadSequence,
        decks: _state.decks,
        queue: _catchUpSourceQueue,
        globalDueCount: _state.globalDueCount,
        globalDueUpdatedAt: _state.globalDueUpdatedAt,
      ),
    );
    // The local ACK already protects this rating across process death. Give
    // recent mistakes time to be corrected before handing them to transport.
    _scheduleReviewSync();
    if (!_state.offline) {
      _syncInBackground(_flushOutbox(preserveUndo: true));
    }
  }

  Future<({CatchUpView view, String? stream, List<ReviewCard> source})?>
  _recordCatchUpReview(
    ReviewCard card, {
    required bool countsTowardsGlobalDue,
    required String? ownerScope,
    required bool Function() canWrite,
  }) async {
    if (!canWrite()) return null;
    final initial = _state.catchUp;
    if (!countsTowardsGlobalDue) {
      return (
        view: initial,
        stream: null,
        source: List<ReviewCard>.unmodifiable([
          if (!_catchUpSourceQueue.any((candidate) => candidate.id == card.id))
            card,
          ..._catchUpSourceQueue,
        ]),
      );
    }

    final now = clock();
    final today = BacklogCatchUp.dayKey(now);
    CatchUpLocalState? local;
    // A dismissed episode is read too: its stream decides whether this
    // rating may end it.
    if (!initial.isNone) {
      try {
        local = BacklogCatchUp.normalizeLocalState(
          await store.loadCatchUpState(),
          now,
        );
      } catch (_) {
        // The review already has its durable ACK. Optional progress must not
        // leave the rated card visible and invite a second event for it.
        debugPrint('Recall: catch-up progress read skipped (non-fatal)');
      }
    }
    if (!canWrite()) return null;
    // A binding is consulted only in the published view's construction
    // context. A view retained across a failed or offline load outlives the
    // loads that kept it, so match the published binding rather than the live
    // load sequence; a rebuilt view supersedes older bindings on its own.
    final publishedToken = _catchUpViewDays[_state.catchUp]?.loadToken;
    int publishedProgress(CatchUpView view) {
      final context = _catchUpViewDays[view];
      return view.isActive &&
              context != null &&
              publishedToken != null &&
              context.loadToken == publishedToken &&
              context.ownerScope == ownerScope &&
              context.dayKey == today
          ? view.completedToday
          : 0;
    }

    // Fix the increment once. A refresh can read our saved progress while a
    // retry waits on native persistence; it must not count this rating again.
    final active = initial.isActive || _state.catchUp.isActive;
    var completedToday = local?.mode == CatchUpMode.active
        ? local!.completedToday
        : math.max(
            publishedProgress(initial),
            publishedProgress(_state.catchUp),
          );
    final ratingProgress = _catchUpRatingProgress;
    if (ratingProgress != null &&
        ratingProgress.loadToken == _loadSequence &&
        ratingProgress.ownerScope == ownerScope &&
        ratingProgress.state.mode == CatchUpMode.active &&
        ratingProgress.state.dayKey == today) {
      // A refused optional save does not undo a completed local rating. A
      // newer native count can still raise this same-owner, same-day floor.
      completedToday = math.max(
        completedToday,
        ratingProgress.state.completedToday,
      );
    }
    if (active) completedToday++;
    // An unreadable episode keeps the former behaviour: any stream may end it.
    final episodeStream = local?.deckStream;
    final mayEndEpisode =
        local?.endsFrom(CatchUpLocalState.streamFor(_state.deckFilter)) ?? true;

    while (canWrite()) {
      final current = _state.catchUp;
      final source = _catchUpSourceQueue;
      // A fresh outbox-filtered source may already omit the rated card. Count
      // the remaining cards directly so that refresh never decrements it twice.
      final dueCount = source
          .where(
            (candidate) =>
                candidate.id != card.id &&
                !_ratedCatchUpCardIds.contains(candidate.id) &&
                _countsTowardsGlobalDue(candidate),
          )
          .length;
      var mode = current.isNone ? initial.mode : current.mode;
      if (active && mode == CatchUpMode.none) mode = CatchUpMode.active;
      final activeCompleted = completedToday;
      final before = _bindCatchUpViewDay(
        current.copyWith(
          mode: mode,
          dueCount: dueCount + 1,
          completedToday: mode == CatchUpMode.active
              ? activeCompleted - 1
              : current.completedToday,
        ),
        now,
      );
      var nextCompleted = mode == CatchUpMode.active
          ? activeCompleted
          : current.completedToday;
      if (dueCount == 0 ||
          (mode == CatchUpMode.dismissed && dueCount <= current.threshold)) {
        mode = CatchUpMode.none;
        nextCompleted = 0;
      }
      final next = _bindCatchUpViewDay(
        current.copyWith(
          mode: mode,
          dueCount: dueCount,
          completedToday: nextCompleted,
        ),
        now,
      );
      bool contextCurrent() =>
          canWrite() &&
          identical(current, _state.catchUp) &&
          identical(source, _catchUpSourceQueue);
      if (next.isNone && !before.isNone && mayEndEpisode) {
        await _saveCatchUpStateQuietly(
          CatchUpLocalState.none,
          ownerScope: ownerScope,
          canWrite: contextCurrent,
        );
      } else if (next.isActive || (next.isNone && before.isActive)) {
        // Finishing another stream's deck still counts towards today's cap
        // of the episode it leaves running.
        await _saveCatchUpStateQuietly(
          CatchUpLocalState(
            mode: CatchUpMode.active,
            dayKey: BacklogCatchUp.dayKey(now),
            completedToday: activeCompleted,
            deckStream: episodeStream,
          ),
          ownerScope: ownerScope,
          canWrite: contextCurrent,
        );
      }
      if (!canWrite()) return null;
      if (!contextCurrent()) continue;
      if (active) {
        _catchUpRatingProgress = (
          loadToken: _loadSequence,
          ownerScope: ownerScope,
          state: CatchUpLocalState(
            mode: CatchUpMode.active,
            dayKey: BacklogCatchUp.dayKey(now),
            completedToday: activeCompleted,
            deckStream: episodeStream,
          ),
        );
      }
      _catchUpProgressRevision++;
      // Publish before returning across an async boundary. The rating caller
      // keeps whatever newer refresh metadata arrives after this point.
      _set(_state.copyWith(catchUp: next));
      return (
        view: before,
        stream: episodeStream,
        source: List<ReviewCard>.unmodifiable([
          if (!source.any((candidate) => candidate.id == card.id)) card,
          ...source,
        ]),
      );
    }
    return null;
  }

  Future<void> _restoreCatchUpState(
    CatchUpView view, {
    required String? episodeStream,
    required String? ownerScope,
    required bool Function() canWrite,
  }) async {
    if (!canWrite()) return;
    final stream = CatchUpLocalState.streamFor(_state.deckFilter);
    if (view.mode == CatchUpMode.none) {
      // Undo in a deck with no episode of its own leaves another stream's
      // episode as it was. An unreadable state keeps the former clear.
      var raw = CatchUpLocalState.none;
      try {
        raw = await store.loadCatchUpStateForOwner(ownerScope);
      } catch (_) {
        debugPrint('Recall: catch-up undo read skipped (non-fatal)');
      }
      if (!canWrite()) return;
      if (raw.endsFrom(stream)) {
        await _saveCatchUpStateQuietly(
          CatchUpLocalState.none,
          ownerScope: ownerScope,
          canWrite: canWrite,
        );
      }
      if (!canWrite()) return;
      _catchUpRatingProgress = null;
      _catchUpProgressRevision++;
      return;
    }
    final now = clock();
    final raw = await store.loadCatchUpStateForOwner(ownerScope);
    if (!canWrite()) return;
    final local = BacklogCatchUp.normalizeLocalState(raw, now);
    final completedToday =
        raw.mode == CatchUpMode.none || raw.dayKey == BacklogCatchUp.dayKey(now)
        ? view.completedToday
        : local.completedToday;
    await _saveCatchUpStateQuietly(
      CatchUpLocalState(
        mode: view.mode,
        dayKey: BacklogCatchUp.dayKey(now),
        completedToday: completedToday,
        // A rating that ended the episode restores it to the stream that
        // owned it; all decks can end a single deck's episode.
        deckStream: raw.mode == CatchUpMode.none
            ? episodeStream ?? stream
            : raw.deckStream,
      ),
      ownerScope: ownerScope,
      canWrite: canWrite,
    );
    if (!canWrite()) return;
    _catchUpRatingProgress = null;
    _catchUpProgressRevision++;
  }

  /// Rebuild what an Undo restores around a newer [source] and [view].
  void _refreshCatchUpUndo(List<ReviewCard> source, CatchUpView view) {
    for (var index = 0; index < _undoHistory.length; index++) {
      final undo = _undoHistory[index];
      final restored = [
        for (final record in _undoHistory.skip(index))
          if (!source.any((card) => card.id == record.card.id)) record.card,
      ];
      undo.catchUp = _bindCatchUpViewDay(
        view.copyWith(
          mode: undo.catchUp.mode,
          dueCount:
              view.dueCount + restored.where(_countsTowardsGlobalDue).length,
          completedToday: undo.catchUp.completedToday,
        ),
        clock(),
      );
      undo.catchUpSourceQueue = List<ReviewCard>.unmodifiable([
        ...restored,
        ...source,
      ]);
    }
  }

  // --- Flag a bad card (report to the desktop revision pipeline) ---

  /// Reasons a card can be flagged — the CHECK-constrained `reason` values the
  /// note_flags table accepts.
  static const Set<String> flagReasons = {
    'wrong',
    'confusing',
    'too_long',
    'duplicate',
    'like',
    ...hideReasons,
  };

  /// One-tap reasons that also take the card out of rotation until the weekly
  /// review resolves the flag: `dislike` asks for a rewrite, `delete` asks for
  /// removal.
  static const Set<String> hideReasons = LocalReviewStore.hideReasons;

  /// Flag-outbox entry kind that withdraws an undone one-tap flag on the
  /// server. Plain flag entries carry no `op`.
  static const String dismissOp = LocalReviewStore.dismissOp;

  /// Queue a bad-card report for the current card and kick off a flag flush.
  /// Flagging is a pure side-channel: it never rates, skips, or advances the
  /// card, and the review flow is left entirely untouched. Flagging the same
  /// card twice is allowed (no client-side dedupe). A no-op with no current
  /// card or an unrecognized reason.
  ///
  /// The record is durable: it lands in a separate flag outbox and, like a
  /// review, survives an offline session. Its `client_id` comes from the same
  /// install-scoped minter reviews use, so it stays unique across restarts and
  /// across devices — `note_flags` dedupes on it exactly like `review_log`.
  Future<void> flag(String reason) =>
      reason == 'like' ? toggleLike() : _runStudyAction(() => _flag(reason));

  /// Likes use the flag outbox but leave the current review untouched.
  Future<void> toggleLike() => _runStudyAction(_toggleLike);

  Future<void> _toggleLike() async {
    final card = _state.current;
    if (card == null || _rateInFlight || _likeInFlight) return;
    _likeInFlight = true;
    _likesRevision++;
    notifyListeners();
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final generation = _sessionSetupGeneration;
    bool ownsSession() =>
        generation == _sessionSetupGeneration &&
        _flushStillOwnsSession(ownerId, ownerScope);
    try {
      final existing = _likedFlags
          .where((f) => f['card_id'] == card.id)
          .toList();
      // A retry of an unknown native commit keeps the exact event and intent.
      final retry = _unconfirmedLikeEntry;
      final Map<String, dynamic> entry;
      if (retry != null && retry['card_id'] == card.id) {
        entry = retry;
      } else if (existing.isEmpty) {
        final clientId = await _flagClientId();
        if (!ownsSession()) return;
        entry = {
          'card_id': card.id,
          'guid': card.guid,
          'reason': 'like',
          'flagged_at': clock().toUtc().toIso8601String(),
          'device': api.device,
          'client_id': clientId,
        };
      } else {
        // Replace a pending insert with a withdrawal, including a lost ACK.
        // The serialized flush finishes an active insert before withdrawing it.
        entry = {
          'op': dismissOp,
          'reason': 'like',
          'card_id': card.id,
          'client_id': existing.first['client_id'],
          'like_client_ids': [for (final flag in existing) flag['client_id']],
        };
      }
      final clientId = entry['client_id'] as String;
      try {
        await store.enqueueFlag(entry);
      } catch (error, stackTrace) {
        final int? saved;
        try {
          saved = await _savedDespite(
            error,
            stackTrace,
            () => entry['op'] == dismissOp
                ? store.settleUnknownFlagWithdrawal(
                    entry,
                    ownerScope: ownerScope,
                  )
                : store.settleUnknownFlag(clientId, ownerScope: ownerScope),
          );
        } on StudyActionUnconfirmedException {
          if (ownsSession()) _unconfirmedLikeEntry = entry;
          _unconfirmedFlag = (clientId: clientId, ownerScope: ownerScope);
          if (ownsSession()) _showFlagNotice(saveUnconfirmedNotice);
          rethrow;
        }
        if (saved == null) {
          if (ownsSession()) _showFlagNotice(saveRefusedNotice);
          _throwNotSaved(error, stackTrace);
        }
      }
      if (!ownsSession()) return;
      _unconfirmedLikeEntry = null;
      if (_unconfirmedFlag?.clientId == clientId) _unconfirmedFlag = null;
      _likedFlags = _mergeLikedFlags(_likedFlags, [entry]);
      _likesRevision++;
      await _cacheLikedFlags(ownerScope, ownsSession);
      if (!ownsSession()) return;
      _showFlagNotice(
        entry['op'] == dismissOp ? 'Like removed' : 'Liked · keep this style',
      );
      _syncInBackground(_flushFlagOutbox());
    } finally {
      _likeInFlight = false;
      notifyListeners();
    }
  }

  Future<void> _flag(String reason) async {
    final card = _state.current;
    if (card == null ||
        !flagReasons.contains(reason) ||
        hideReasons.contains(reason)) {
      return;
    }
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final sessionGeneration = _sessionSetupGeneration;
    bool ownsSession() =>
        sessionGeneration == _sessionSetupGeneration &&
        _flushStillOwnsSession(ownerId, ownerScope);
    final clientId = await _flagClientId();
    if (!ownsSession()) return;
    final entry = <String, dynamic>{
      'card_id': card.id,
      'guid': card.guid,
      'reason': reason,
      'flagged_at': clock().toUtc().toIso8601String(),
      'device': api.device,
      'client_id': clientId,
    };
    try {
      await store.enqueueFlag(entry);
    } catch (error, stackTrace) {
      final int? saved;
      try {
        saved = await _savedDespite(
          error,
          stackTrace,
          () => store.settleUnknownFlag(clientId, ownerScope: ownerScope),
        );
      } on StudyActionUnconfirmedException {
        _unconfirmedFlag = (clientId: clientId, ownerScope: ownerScope);
        if (ownsSession()) _showFlagNotice(saveUnconfirmedNotice);
        rethrow;
      }
      if (saved == null) {
        if (ownsSession()) _showFlagNotice(saveRefusedNotice);
        _throwNotSaved(error, stackTrace);
      }
    }
    if (!ownsSession()) return;
    _showFlagNotice('Flagged for the weekly review');
    // Send behind the UI; a failure (e.g. table not created yet) just leaves
    // the flag queued for the next flush.
    _syncInBackground(_flushFlagOutbox());
  }

  /// One-tap flag that also hides the card: it is queued durably like any
  /// flag, the card leaves the queue without a rating, and it stays hidden
  /// until the weekly review resolves or dismisses the flag. The undo button
  /// brings it back.
  Future<void> hideCurrent(String reason) =>
      _runStudyAction(() => _hideCurrent(reason), changesDue: true);

  Future<void> _hideCurrent(String reason) async {
    final card = _state.current;
    if (card == null ||
        !hideReasons.contains(reason) ||
        _undoInFlight ||
        _rateInFlight) {
      return;
    }
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final sessionGeneration = _sessionSetupGeneration;
    bool ownsSession() =>
        sessionGeneration == _sessionSetupGeneration &&
        _flushStillOwnsSession(ownerId, ownerScope);
    _rateInFlight = true;
    // Mark the interaction and hide the card before any await, so a refresh
    // landing meanwhile keeps this session's queue and filters the card out.
    _interactionGeneration++;
    _hidesInFlight.add(card.id);
    notifyListeners();
    void restoreVisibility() {
      if (!ownsSession()) return;
      // Nothing durable was recorded for this hide.
      _hidesInFlight.remove(card.id);
    }

    try {
      final String clientId;
      try {
        clientId = await _flagClientId();
      } catch (_) {
        restoreVisibility();
        rethrow;
      }
      if (!ownsSession()) return;
      try {
        await store.enqueueFlag(<String, dynamic>{
          'card_id': card.id,
          'guid': card.guid,
          'reason': reason,
          'flagged_at': clock().toUtc().toIso8601String(),
          'device': api.device,
          'client_id': clientId,
        });
      } catch (error, stackTrace) {
        final int? saved;
        try {
          saved = await _savedDespite(
            error,
            stackTrace,
            () => store.settleUnknownFlag(clientId, ownerScope: ownerScope),
          );
        } on StudyActionUnconfirmedException {
          restoreVisibility();
          _unconfirmedFlag = (clientId: clientId, ownerScope: ownerScope);
          if (ownsSession()) _showFlagNotice(saveUnconfirmedNotice);
          rethrow;
        }
        if (saved == null) {
          restoreVisibility();
          if (ownsSession()) _showFlagNotice(saveRefusedNotice);
          _throwNotSaved(error, stackTrace);
        }
      }
      if (!ownsSession()) return;
      _hidesInFlight.remove(card.id);
      final flag = (cardId: card.id, clientId: clientId);
      _hiddenFlags = {..._hiddenFlags, flag};
      _hiddenEditsDuringRead?[flag] = true;
      unawaited(
        _quietly(() => store.addHiddenCard(card.id, clientId: clientId)),
      );
      if (_state.current?.id != card.id) {
        // The queue changed under the awaits and now shows another card.
        // Drop the hidden one from what is still ahead; there is no position
        // of ours to advance or restore.
        final upcoming = _state.index + 1;
        if (_state.queue.skip(upcoming).any((c) => c.id == card.id)) {
          _set(
            _state.copyWith(
              queue: [
                ..._state.queue.take(upcoming),
                for (final c in _state.queue.skip(upcoming))
                  if (c.id != card.id) c,
              ],
            ),
          );
        }
        _showFlagNotice(
          reason == 'delete'
              ? 'Marked for deletion'
              : 'Hidden until Sunday review',
        );
        return;
      }
      _undoHistory.clear();
      final countsTowardsGlobalDue = _countsTowardsGlobalDue(card);
      _hideUndo = _HideUndoRecord(
        card: card,
        index: _state.index,
        queueSession: _queueSession,
        clientId: clientId,
        bonus: _aheadSession,
        reducedGlobalDue:
            countsTowardsGlobalDue && (_state.globalDueCount ?? 0) > 0,
      );
      _showFlagNotice(
        reason == 'delete'
            ? 'Marked for deletion'
            : 'Hidden until Sunday review',
      );
      haptics.rating();
      final globalDueCount = _state.globalDueCount;
      _set(
        _state.copyWith(
          index: _state.index + 1,
          showBack: false,
          globalDueCount: !countsTowardsGlobalDue || globalDueCount == null
              ? globalDueCount
              : (globalDueCount - 1).clamp(0, globalDueCount),
        ),
      );
      if (_state.isDone) haptics.completion();
    } finally {
      _rateInFlight = false;
      if (_pruneAfterAction) _removeHiddenQuestions();
      notifyListeners();
    }
    _syncInBackground(_flushFlagOutbox());
  }

  _HideUndoRecord? _hideUndo;

  Future<void> _undoHide(_HideUndoRecord record) async {
    final ownerScope = store.activeOwnerScope;
    final ownsSession = _sessionGuard();
    // A queued entry is not proof the server never saw the flag: a commit
    // whose reply was lost stays queued too. Record the withdrawal before
    // transport, atomically replacing any queued hide so a refused write or
    // process exit never leaves neither operation on disk.
    final withdrawal = <String, dynamic>{
      'op': dismissOp,
      'card_id': record.card.id,
      'client_id': record.clientId,
    };
    // A refresh may have omitted this card. Restore its snapshot while
    // the hide still covers it, before the withdrawal can survive a crash.
    final card = record.card;
    final missing = !_catchUpSourceQueue.any((other) => other.id == card.id);
    final count = _state.globalDueCount;
    final restoredCount = !record.reducedGlobalDue || count == null
        ? count
        : count + 1;
    if (missing && !record.bonus) {
      try {
        await store.prepareHiddenUndo(
          _savedQueue(
            changedCardId: card.id,
            decks: _state.decks,
            queue: [card, ..._catchUpSourceQueue],
            steps: _steps,
            globalDueCount: restoredCount,
            globalDueUpdatedAt: _state.globalDueUpdatedAt,
          ),
          ownerScope: ownerScope,
        );
      } catch (_) {
        if (ownsSession()) _showFlagNotice(undoNotSavedNotice);
        return;
      }
      if (!ownsSession()) return;
    }
    try {
      // enqueueFlag captures this verified owner's namespace synchronously.
      await store.enqueueFlag(withdrawal);
    } catch (error, stackTrace) {
      int? saved;
      try {
        saved = await _savedDespite(
          error,
          stackTrace,
          () => store.settleUnknownFlagWithdrawal(
            withdrawal,
            ownerScope: ownerScope,
          ),
        );
      } on StudyActionUnconfirmedException {
        // Retry the read, never the write. The first native read can fail
        // independently of a withdrawal that has already committed.
        try {
          saved = await store.settleUnknownFlagWithdrawal(
            withdrawal,
            ownerScope: ownerScope,
          );
        } catch (_) {
          // Still unreadable. Leave the same withdrawal available for retry.
        }
      }
      if (saved == null) {
        if (ownsSession()) _showFlagNotice(undoNotSavedNotice);
        return;
      }
    }
    final flag = (cardId: record.card.id, clientId: record.clientId);
    unawaited(
      _quietly(() => store.removeHiddenFlag(flag, ownerScope: ownerScope)),
    );
    if (!ownsSession()) return;
    _undone++;
    _hideUndo = null;
    _hiddenFlags = {..._hiddenFlags}..remove(flag);
    _hiddenEditsDuringRead?[flag] = false;
    _clearFlagNotice();
    // Only the queued withdrawal goes out. A send of the mark itself may
    // still be running, and overtaking it would withdraw nothing.
    _syncInBackground(_flushFlagOutbox());
    if (card.isTimedStep) {
      _steps.putIfAbsent(card.id, () => card);
    } else if (missing && !record.bonus) {
      _catchUpSourceQueue = [card, ..._catchUpSourceQueue];
    }
    final place = _placeBack(card, record.index, record.queueSession);
    _set(
      _state.copyWith(
        queue: place?.queue,
        index: place?.index,
        showBack: place == null ? null : false,
        globalDueCount: restoredCount,
      ),
    );
    haptics.undo();
  }

  /// The cached hidden set plus the durable flag outbox. The outbox is the
  /// crash-safe record: the cache write after a hide is best-effort, so a
  /// queued hide must count even if the cache never saw it.
  /// Returns null when another load or account superseded these reads.
  Future<Set<HiddenFlag>?> _loadHiddenCardsQuietly() async {
    final loadToken = _loadSequence;
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    bool stillCurrent() =>
        loadToken == _loadSequence &&
        ownerId == api.currentUser?.id &&
        _flushStillOwnsSession(ownerId, ownerScope);
    if (!stillCurrent()) return null;
    try {
      final hidden = await store.hiddenFlags();
      return stillCurrent() ? hidden : null;
    } catch (_) {
      return stillCurrent() ? _hiddenFlags : null;
    }
  }

  /// Replace the hidden set with the server's open hide flags plus any that
  /// have not synced. A failed read keeps the local set, so an outage never
  /// brings hidden cards back.
  Future<void> _refreshHiddenCards() async {
    final loadToken = _loadSequence;
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    bool stillCurrent() =>
        loadToken == _loadSequence &&
        ownerId == api.currentUser?.id &&
        _flushStillOwnsSession(ownerId, ownerScope);
    if (!stillCurrent()) return;
    final before = _hiddenFlags;
    final edited = _hiddenEditsDuringRead = <HiddenFlag, bool>{};
    try {
      // Read the local queue before the server: a flag delivered between the
      // two reads is then either still queued here or already visible there.
      final List<Map<String, dynamic>> pending;
      try {
        pending = await store.flagOutbox(ownerScope: ownerScope);
      } catch (_) {
        return;
      }
      if (!stillCurrent()) return;
      Set<HiddenFlag>? server;
      try {
        server = await api.fetchHiddenFlags();
      } catch (_) {
        server = null;
      }
      if (!stillCurrent()) return;
      // On a failed server read, reconcile against the local set as it was
      // when the read started. In both cases newer local actions win over the
      // earlier outbox snapshot. An Undo only removes its own hide event.
      final next = LocalReviewStore.applyPendingFlagOps(
        server ?? before,
        pending,
      );
      for (final edit in edited.entries) {
        if (edit.value) {
          next.add(edit.key);
        } else {
          next.remove(edit.key);
        }
      }
      if (server == null && setEquals(next, _hiddenFlags)) return;
      _hiddenFlags = next;
      unawaited(
        _quietly(
          () => store.replaceHiddenFlags(
            next,
            ownerScope: ownerScope,
            canWrite: stillCurrent,
          ),
        ),
      );
      _removeHiddenQuestions();
    } finally {
      if (identical(_hiddenEditsDuringRead, edited)) {
        _hiddenEditsDuringRead = null;
      }
    }
  }

  bool _pruneAfterAction = false;

  // A successful hidden-list read is authoritative even when the queue
  // fetch fails. Preserve the consumed prefix for Undo and never change
  // the card underneath a pending rating or hide.
  void _removeHiddenQuestions() {
    _pruneAfterAction = _rateInFlight;
    if (_rateInFlight || _disposed || _hiddenFlags.isEmpty) return;
    final hidden = _hiddenCardIds;
    final index = _state.index;
    final remaining = _state.queue.skip(index);
    if (!remaining.any((card) => hidden.contains(card.id))) return;
    _set(
      _state.copyWith(
        queue: [
          ..._state.queue.take(index),
          for (final card in remaining)
            if (!hidden.contains(card.id)) card,
        ],
        showBack: _state.showBack && !hidden.contains(_state.current?.id),
      ),
    );
  }

  Future<void> _quietly(Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {
      debugPrint('Recall: hidden-card cache write skipped (non-fatal)');
    }
  }

  // --- Like preferences ---

  List<Map<String, dynamic>> _mergeLikedFlags(
    List<Map<String, dynamic>> base,
    List<Map<String, dynamic>> pending,
  ) {
    final next = [for (final flag in base) Map<String, dynamic>.from(flag)];
    for (final flag in pending.where((f) => f['reason'] == 'like')) {
      if (flag['op'] == dismissOp) {
        next.removeWhere((f) => f['card_id'] == flag['card_id']);
      } else if (!next.any((f) => f['client_id'] == flag['client_id'])) {
        next.add(flag);
      }
    }
    return next;
  }

  Future<void> _cacheLikedFlags(String? ownerScope, bool Function() canWrite) =>
      _quietly(
        () => store.replaceLikedFlags(
          _likedFlags,
          ownerScope: ownerScope,
          canWrite: canWrite,
        ),
      );

  Future<void> _loadLikedFlags() async {
    if (_likeInFlight) return;
    final loadToken = _loadSequence;
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final revision = _likesRevision;
    try {
      final cached = await store.likedFlags(ownerScope: ownerScope);
      final pending = await store.flagOutbox(ownerScope: ownerScope);
      if (loadToken != _loadSequence ||
          revision != _likesRevision ||
          !_flushStillOwnsSession(ownerId, ownerScope)) {
        return;
      }
      _likedFlags = _mergeLikedFlags(cached, pending);
    } catch (_) {
      /* Keep the in-memory preference if cache reads fail. */
    }
  }

  Future<void> _refreshLikedFlags() async {
    if (_likeInFlight) return;
    final loadToken = _loadSequence;
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final revision = _likesRevision;
    bool stillCurrent() =>
        loadToken == _loadSequence &&
        revision == _likesRevision &&
        _flushStillOwnsSession(ownerId, ownerScope);
    try {
      // Capture pending writes before server reads so a concurrent ACK is safe.
      final pending = await store.flagOutbox(ownerScope: ownerScope);
      final server = await api.fetchLikedFlags();
      if (!stillCurrent()) return;
      _likedFlags = _mergeLikedFlags(server, pending);
      await _cacheLikedFlags(ownerScope, stillCurrent);
      if (stillCurrent()) notifyListeners();
    } catch (_) {
      /* Offline: the cache and durable outbox retain likes. */
    }
  }

  // --- Flag notice ---

  String? _flagNotice;
  Timer? _flagNoticeTimer;

  /// A short, inline confirmation for the last flag. It sits in the header,
  /// never over the rating buttons, and fades on its own.
  String? get flagNotice => _flagNotice;

  /// A save the device storage refused before commit. Nothing was stored, so
  /// the action is neither shown nor sent.
  static bool _isRefusedSave(Object error) =>
      error is LocalOutboxWriteException ||
      error is LocalPreferenceWriteNotCommitted;

  /// The pending count when a failed save is in fact stored, or null when it
  /// is not. A refused save never is. A thrown save has unknown commit status,
  /// so native truth decides. A failed read of it proves nothing either way:
  /// the original failure then propagates as [StudyActionUnconfirmedException].
  Future<int?> _savedDespite(
    Object error,
    StackTrace stackTrace,
    Future<int?> Function() settle,
  ) async {
    if (_isRefusedSave(error)) return null;
    try {
      return await settle();
    } catch (_) {
      Error.throwWithStackTrace(
        StudyActionUnconfirmedException(error),
        stackTrace,
      );
    }
  }

  /// A rating whose thrown write could not be checked against native truth.
  ({
    int cardId,
    String clientId,
    String? ownerScope,
    Map<String, dynamic> entry,
    Rating rating,
  })?
  _unconfirmedReview;

  /// The flag counterpart of [_unconfirmedReview].
  ({String clientId, String? ownerScope})? _unconfirmedFlag;

  /// The id for a rating of [cardId]. The redo of an unconfirmed rating reuses
  /// its id, so a copy already stored stays the only one and the server can
  /// never apply both. Any other unconfirmed rating is settled against native
  /// truth first, so its quarantine cannot block this one.
  Future<String> _reviewClientId(int cardId, String? ownerScope) async {
    final unconfirmed = _unconfirmedReview;
    if (unconfirmed != null) {
      if (unconfirmed.cardId == cardId &&
          unconfirmed.ownerScope == ownerScope) {
        return unconfirmed.clientId;
      }
      try {
        await store.settleUnknownReview(
          unconfirmed.clientId,
          ownerScope: unconfirmed.ownerScope,
        );
        _confirmedReview(unconfirmed.clientId);
      } catch (_) {
        // Still unreadable: keep it, so a later rating can settle it.
      }
    }
    return store.newEventId();
  }

  /// Forget [clientId] once native truth or a definite refusal settled it.
  void _confirmedReview(String clientId) {
    if (_unconfirmedReview?.clientId == clientId) _unconfirmedReview = null;
  }

  /// A fresh flag id, after settling an unconfirmed flag against native truth
  /// so its quarantine cannot block this one. A stored copy simply stays; a
  /// repeated report of a card is harmless, unlike a repeated rating.
  Future<String> _flagClientId() async {
    final unconfirmed = _unconfirmedFlag;
    if (unconfirmed != null) {
      try {
        await store.settleUnknownFlag(
          unconfirmed.clientId,
          ownerScope: unconfirmed.ownerScope,
        );
        if (identical(_unconfirmedFlag, unconfirmed)) _unconfirmedFlag = null;
      } catch (_) {
        // Still unreadable: keep it, so a later flag can settle it.
      }
    }
    return store.newEventId();
  }

  /// Report an unsaved action to the caller. A refusal keeps its own type; an
  /// unknown-commit failure that native truth showed absent is wrapped, so
  /// every gesture can absorb both once the notice is shown.
  static Never _throwNotSaved(Object error, StackTrace stackTrace) =>
      Error.throwWithStackTrace(
        _isRefusedSave(error) ? error : StudyActionNotSavedException(error),
        stackTrace,
      );

  void _showFlagNotice(String text) {
    _flagNoticeTimer?.cancel();
    _flagNotice = text;
    _flagNoticeTimer = Timer(const Duration(seconds: 3), _clearFlagNotice);
    notifyListeners();
  }

  void _clearFlagNotice() {
    _flagNoticeTimer?.cancel();
    _flagNoticeTimer = null;
    if (_flagNotice == null) return;
    _flagNotice = null;
    notifyListeners();
  }

  // --- Undo (bounded, session-only) ---

  final List<_UndoRecord> _undoHistory = [];
  _UndoRecord? get _undo => _undoHistory.lastOrNull;

  Timer? _reviewSyncTimer;

  void _scheduleReviewSync() {
    _reviewSyncTimer?.cancel();
    _reviewSyncTimer = null;
    if (reviewSyncDelay == Duration.zero || _disposed) return;
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    _reviewSyncTimer = Timer(reviewSyncDelay, () {
      _reviewSyncTimer = null;
      if (!_disposed &&
          !_state.offline &&
          ownerId == api.currentUser?.id &&
          _flushStillOwnsSession(ownerId, ownerScope)) {
        _syncInBackground(_flushOutbox(preserveUndo: true));
      }
    });
  }

  Set<Object> get _heldReviewIds => {
    if (_reviewSyncTimer?.isActive == true)
      for (final undo in _undoHistory) undo.clientId,
    ?_ratingClientId,
    if (_unconfirmedReview != null) _unconfirmedReview!.clientId,
  };

  /// The Undo now running. It always finishes, and whatever replaces the
  /// queue waits for it. Another account's session drops it instead.
  Completer<void>? _undoRun;
  bool get _undoInFlight => _undoRun != null;

  /// The rating that Undo is taking back. No sender may begin with it.
  Object? _undoingId;

  /// Counts what was taken back, so a reader can tell that its view of what
  /// waits on this phone is no longer true.
  int _undone = 0;

  /// The question restored during this load, if any.
  ReviewCard? _returned;

  /// Changes with every new queue. A card taken back returns to its own
  /// place only in the queue it was in.
  int _queueSession = 0;

  Future<void> _undoSettled() async {
    while (_undoInFlight) {
      await _undoRun!.future;
    }
  }

  bool _undoCameIn(int undone) => _undoInFlight || undone != _undone;

  /// Whether the most recent rating or hide can still be reverted.
  bool get canUndo => !_rateInFlight && (_undo != null || _hideUndo != null);

  /// True while [undo] is completing. [rate] is blocked for the duration and
  /// the UI disables Undo, so nothing can interleave with the
  /// queue restore.
  bool get undoInFlight => _undoInFlight;

  /// Undo only a review that has never been sent. Once sending begins, even
  /// a lost response can represent a committed review. Remote Undo stays
  /// unavailable until an atomic server contract exists.
  ///
  /// Taking back and showing are two things. What is saved on this phone
  /// decides whether Undo works; a refresh or a new queue only changes where
  /// the card appears.
  Future<void> undo() => _runStudyAction(_undoCurrentAction, changesDue: true);

  Future<void> _undoCurrentAction() async {
    if (_rateInFlight || _undoInFlight) return;
    final hidden = _hideUndo;
    final rated = _undo;
    if (hidden == null && rated == null) return;
    final ownerScope = store.activeOwnerScope;
    final ownsSession = _sessionGuard();
    final run = _undoRun = Completer<void>();
    if (hidden == null) _undoingId = rated!.clientId;
    notifyListeners(); // disable Undo for the duration
    var tooLate = false;
    try {
      if (hidden != null) {
        await _undoHide(hidden);
      } else {
        tooLate = !await _undoRating(rated!, ownerScope, ownsSession);
      }
    } finally {
      if (identical(_undoRun, run)) {
        _undoRun = null;
        _undoingId = null;
      }
      run.complete();
      notifyListeners(); // re-enable rating; also covers the early returns
    }
    // That rating stands, so study goes on while its sending settles.
    if (tooLate) await _sayTooLate(rated!.clientId, ownerScope, ownsSession);
  }

  bool Function() _sessionGuard() {
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    final generation = _sessionSetupGeneration;
    return () =>
        !_disposed &&
        generation == _sessionSetupGeneration &&
        _flushStillOwnsSession(ownerId, ownerScope);
  }

  /// Returns false when the sending of [u] began first.
  Future<bool> _undoRating(
    _UndoRecord u,
    String? ownerScope,
    bool Function() ownsSession,
  ) async {
    final card = u.card;
    // What it was like before that rating, on top of what is true by now.
    Map<int, ReviewCard> steps() => {
      for (final step in _steps.values)
        if (step.id != card.id) step.id: step,
      if (card.isTimedStep) card.id: card,
    };
    List<ReviewCard> source() => u.bonus || card.isTimedStep
        ? [
            for (final other in u.catchUpSourceQueue)
              if (other.id != card.id) other,
          ]
        : u.catchUpSourceQueue;
    int? globalDueCount() {
      final count = _state.globalDueCount;
      return !u.reducedGlobalDue || count == null ? count : count + 1;
    }

    final ({bool removed, int remaining}) result;
    try {
      // The user's local removal remains valid in its original namespace even
      // if an account change supersedes its presentation while waiting.
      result = await store.removeEntry(
        u.clientId,
        ownerScope: ownerScope,
        restored: _savedQueue(
          countRestoredBy: u.reducedGlobalDue ? u.clientId : null,
          changedCardId: card.id,
          decks: _state.decks,
          queue: source(),
          steps: steps(),
          globalDueCount: globalDueCount(),
          globalDueUpdatedAt: _state.globalDueUpdatedAt,
        ),
      );
    } catch (_) {
      // The rating is still saved, so it can still be taken back.
      if (ownsSession()) {
        _showFlagNotice(undoNotSavedNotice);
        if (_reviewSyncTimer?.isActive != true) _scheduleReviewSync();
      }
      return true;
    }
    if (!ownsSession()) return true;
    if (!result.removed) {
      // Never step over a rating that stands to an older one.
      _undoHistory.clear();
      return false;
    }
    _undone++;
    _undoHistory.remove(u);
    if (result.remaining == 0) {
      _reviewSyncTimer?.cancel();
      _reviewSyncTimer = null;
    }
    _dailyEventsRevision++;
    _dailyEvents.remove('event:${u.clientId}');
    _steps.remove(card.id);
    if (card.isTimedStep) _steps[card.id] = card;
    _ratedCatchUpCardIds.remove(card.id);
    _catchUpSourceQueue = source();
    _clearFlagNotice();
    final place = _placeBack(card, u.index, u.queueSession);
    final reviewed = _state.reviewedThisSession;
    _set(
      _state.copyWith(
        queue: place?.queue,
        index: place?.index,
        showBack: place == null ? null : false,
        reviewedThisSession: reviewed > 0 ? reviewed - 1 : 0,
        globalDueCount: globalDueCount(),
        lastReviewedAt: u.previousLastReviewedAt,
        reviewActivityKnown: u.previousReviewActivityKnown,
        pendingSync: result.remaining,
        catchUp: u.catchUp,
      ),
    );
    // Listeners can synchronously replace the session during notification.
    if (!ownsSession()) return true;
    haptics.undo();
    for (final id in u.addedSuggestions) {
      try {
        await store.completeRemediation(id, now: clock());
        _remediationRevision++;
      } catch (_) {
        debugPrint('Recall: remediation undo skipped (non-fatal)');
      }
      if (!ownsSession()) return true;
    }
    try {
      await _restoreCatchUpState(
        u.catchUp,
        episodeStream: u.catchUpStream,
        ownerScope: ownerScope,
        canWrite: ownsSession,
      );
    } catch (_) {
      debugPrint('Recall: catch-up undo skipped (non-fatal)');
    }
    return true;
  }

  /// Where a card that was taken back goes, and shows it there: its own place
  /// while its queue is still open, otherwise the front of the new one. Null
  /// when another open mark still keeps the card away.
  ({List<ReviewCard> queue, int index})? _placeBack(
    ReviewCard card,
    int index,
    int queueSession,
  ) {
    if (_hiddenCardIds.contains(card.id)) {
      _showFlagNotice(undoneNotice);
      return null;
    }
    _returned = card;
    final queue = _state.queue;
    final at = math.min(
      queueSession == _queueSession ? index : _state.index,
      queue.length,
    );
    final here = at < queue.length && queue[at].id == card.id;
    // A timed retry may already have appeared after this rating.
    final later = queue.skip(here ? at + 1 : at);
    if (here &&
        identical(queue[at], card) &&
        !later.any((other) => other.id == card.id)) {
      return (queue: queue, index: at);
    }
    return (
      queue: [
        ...queue.take(at),
        card,
        for (final other in later)
          if (other.id != card.id) other,
      ],
      index: at,
    );
  }

  /// Only the wording waits here, and never longer than one send may take.
  Future<void> _sayTooLate(
    String clientId,
    String? ownerScope,
    bool Function() ownsSession,
  ) async {
    var waiting = true;
    try {
      await _flushTask?.timeout(reviewSendTimeout, onTimeout: () {});
      waiting = (await store.outbox(
        ownerScope: ownerScope,
      )).any((entry) => entry['client_id'] == clientId);
    } catch (_) {
      // Nothing proves that it arrived.
    }
    if (ownsSession()) {
      _showFlagNotice(waiting ? undoMaybeSentNotice : undoSentNotice);
    }
  }

  bool _countsTowardsGlobalDue(ReviewCard card) {
    final due = card.due;
    return _automaticDeckIds.contains(card.deckId) &&
        !card.isNew &&
        due != null &&
        !due.isAfter(clock().toUtc());
  }

  /// Single-flight outbox flush. Concurrent callers (rate + app-resume +
  /// load) join the in-flight run instead of racing replaceOutbox() against
  /// each other, and a call that arrives mid-run schedules one follow-up pass
  /// so entries enqueued after the outbox was read still go out.
  Future<void>? _flushTask;
  bool _flushFollowUp = false;
  bool _flushPreservesUndo = false;

  Future<void> _flushOutbox({bool preserveUndo = false}) {
    final running = _flushTask;
    if (running != null) {
      _flushFollowUp = true;
      if (!preserveUndo) _flushPreservesUndo = false;
      return running;
    }
    _flushPreservesUndo = preserveUndo;
    final task = _runFlushLoop().whenComplete(() => _flushTask = null);
    _flushTask = task;
    return task;
  }

  Future<void> _runFlushLoop() async {
    do {
      _flushFollowUp = false;
      // After a send timed out, a follow-up pass would only repeat the wait
      // that Undo, Keep going and sign-out are already joining. The next
      // rating, resume or reconnect retries instead.
      if (await _flushOnce(preserveUndo: _flushPreservesUndo)) break;
    } while (_flushFollowUp);
  }

  /// Reviews the server permanently refused, by owner scope and delivery id.
  /// They stay in the durable outbox (and in [ReviewState.pendingSync]) but
  /// are skipped until the app restarts, so one can never hold the rest.
  final Map<String?, Set<Object>> _parkedReviews = {};

  /// Returns true when a send timed out (see [reviewSendTimeout]).
  Future<bool> _flushOnce({required bool preserveUndo}) async {
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    if (!_flushStillOwnsSession(ownerId, ownerScope)) return false;
    final parked = _parkedReviews.putIfAbsent(ownerScope, () => {});
    final undone = _undone;
    final report = await ReviewOutboxDrain(store).run(
      ownerScope: ownerScope,
      ownsSession: () => _flushStillOwnsSession(ownerId, ownerScope),
      applyReview: api.applyReview,
      timeout: reviewSendTimeout,
      clock: clock,
      parked: parked,
      canSend: (entry) =>
          (_undoingId == null || entry['client_id'] != _undoingId) &&
          (!preserveUndo || !_heldReviewIds.contains(entry['client_id'])),
      canBatchMark: (entry) {
        final id = entry['client_id'];
        return id != _ratingClientId &&
            id != _unconfirmedReview?.clientId &&
            !_undoHistory.any((undo) => undo.clientId == id);
      },
      beforeSend: (eventId) {
        final unconfirmed = _unconfirmedReview;
        if (unconfirmed != null &&
            unconfirmed.clientId == eventId &&
            unconfirmed.ownerScope == ownerScope) {
          _unconfirmedReview = (
            cardId: unconfirmed.cardId,
            clientId: unconfirmed.clientId,
            ownerScope: unconfirmed.ownerScope,
            entry: Map<String, dynamic>.unmodifiable({
              ...unconfirmed.entry,
              'delivery_attempted': true,
            }),
            rating: unconfirmed.rating,
          );
        }
        if (_ratingClientId == eventId) _ratingClientId = null;
        final undoCount = _undoHistory.length;
        _undoHistory.removeWhere((undo) => undo.clientId == eventId);
        if (_undoHistory.length != undoCount) notifyListeners();
      },
      reviewsChanged: () => RecallReadCache.of(api).reviewsChanged(),
      onReceipts: (acknowledged) {
        _loadReceipts?.addAll(acknowledged);
        _dailyEventsRevision++;
        _mergeDailyEvents(acknowledged.map(DailyReviewEvent.fromPending));
      },
    );
    if (report == null) return false;
    if (!_flushStillOwnsSession(ownerId, ownerScope)) return report.timedOut;
    // An Undo during this pass may have taken one away after it was counted.
    final remaining = undone == _undone
        ? report.remaining
        : math.min(report.remaining, _state.pendingSync);
    // A delivered review proves the server is reachable again. Without this,
    // a session that went offline mid-way stays offline until its next load,
    // and the rating path keeps every later review off the network. A parked
    // refusal alone does not clear it: only a delivery does.
    //
    // A send that failed before any delivery in this pass is the first
    // evidence of a silent drop (a dead zone that still looks connected). Go
    // offline so later ratings stay local and undoable, instead of each
    // starting a send Undo must wait out. Android's resume and reconnect, the
    // web timer, Keep going and a load retry. A pass that delivered first
    // keeps the delivery's evidence; the next rating's pass decides.
    final sendFailure = report.sendFailure;
    final wentOffline = sendFailure != null && report.delivered == 0;
    final reconnected = _state.offline && report.delivered > 0;
    final serverError = wentOffline
        ? _isServerError(sendFailure)
        : (reconnected ? false : _state.serverError);
    if (_state.pendingSync != remaining ||
        _state.syncErrors != parked.length ||
        reconnected ||
        (wentOffline && !_state.offline) ||
        serverError != _state.serverError) {
      _set(
        _state.copyWith(
          pendingSync: remaining,
          syncErrors: parked.length,
          offline: wentOffline ? true : (reconnected ? false : null),
          serverError: serverError,
        ),
      );
    }
    return report.timedOut;
  }

  /// Production local state is owner-aware, so both the API session and the
  /// hashed storage namespace must still name the account that began a flush.
  /// The unscoped branch preserves the deliberately session-free unit harness.
  bool _flushStillOwnsSession(String? ownerId, String? ownerScope) {
    if (ownerScope == null) return !store.ownerAware;
    return ownerId != null &&
        api.currentUser?.id == ownerId &&
        store.activeOwnerScope == ownerScope &&
        store.isActiveOwner(ownerId);
  }

  /// Single-flight flag flush, structurally identical to [_flushOutbox] but on
  /// its own task so it can never interlock with the review flush. A flag
  /// delivery failure breaks only THIS loop; the review flush (and vice versa)
  /// is entirely unaffected — the two share no task, no state, and no lock hold
  /// beyond the store's per-write serialization.
  Future<void>? _flagFlushTask;
  bool _flagFlushFollowUp = false;

  Future<void> _flushFlagOutbox() {
    final running = _flagFlushTask;
    if (running != null) {
      _flagFlushFollowUp = true;
      return running;
    }
    final task = _runFlagFlushLoop().whenComplete(() => _flagFlushTask = null);
    _flagFlushTask = task;
    return task;
  }

  /// Starts or joins a flag flush, but waits at most [reviewSendTimeout]. A
  /// flag send on a dead connection can stay open for minutes. Unlike a
  /// review, the send itself is never abandoned and re-sent: a hide's queued
  /// withdrawal must not overtake it. The flag stays queued until it settles,
  /// so a caller that needs it delivered (sign-out) still sees it pending.
  Future<void> _flushFlagOutboxBounded() =>
      _flushFlagOutbox().timeout(reviewSendTimeout, onTimeout: () {});

  Future<void> _runFlagFlushLoop() async {
    do {
      _flagFlushFollowUp = false;
      await _flushFlagsOnce();
    } while (_flagFlushFollowUp);
  }

  /// Send queued flags oldest-first. Stops at the first failure (keeps the
  /// rest queued) so a missing note_flags table or a flaky network never drops
  /// a flag; only captured, server-acknowledged identities can be removed.
  /// Flags carry no UI badge, so this stays silent and out of the review path.
  Future<void> _flushFlagsOnce() async {
    final ownerScope = store.activeOwnerScope;
    final ownerId = api.currentUser?.id;
    if (!_flushStillOwnsSession(ownerId, ownerScope)) return;
    final pending = await store.flagOutbox(ownerScope: ownerScope);
    if (pending.isEmpty) return;

    final acknowledged = <Map<String, dynamic>>[];
    final uniqueIds = LocalReviewStore.uniqueDeliveryIds(pending);
    for (final entry in pending) {
      if (!_flushStillOwnsSession(ownerId, ownerScope)) break;
      // A legacy or ambiguous identity cannot be safely removed after ACK.
      // Keep it visible for recovery without reapplying it on every flush.
      if (!uniqueIds.contains(entry['client_id'])) break;
      try {
        // The queue can be shown before the first likes read, or even while
        // offline with no cache. Reconcile at delivery: keep an existing open
        // like instead of creating a second identity, and withdraw all open
        // identities for an unlike, including ones unknown at tap time. A
        // failed read keeps the intent queued rather than guessing.
        final serverLikes = entry['reason'] == 'like'
            ? await api.fetchLikedFlags(
                cardId: (entry['card_id'] as num).toInt(),
              )
            : <Map<String, dynamic>>[];
        if (!_flushStillOwnsSession(ownerId, ownerScope)) break;
        if (entry['op'] == dismissOp) {
          final ids = entry['reason'] == 'like'
              ? {
                  ...(entry['like_client_ids'] as List),
                  for (final flag in serverLikes) flag['client_id'],
                }
              : [entry['client_id']];
          for (final id in ids) {
            if (!_flushStillOwnsSession(ownerId, ownerScope)) return;
            await api.dismissFlag(
              cardId: (entry['card_id'] as num).toInt(),
              clientEventId: id.toString(),
            );
          }
        } else if (serverLikes.isEmpty) {
          await api.applyFlag(entry);
        }
        acknowledged.add(entry);
      } catch (_) {
        debugPrint('Recall: flag sync deferred (table missing?)');
        break;
      }
    }
    await store.removeAcknowledgedFlags(acknowledged, ownerScope: ownerScope);
    if (acknowledged.any((entry) => entry['reason'] == 'like') &&
        _flushStillOwnsSession(ownerId, ownerScope)) {
      await _refreshLikedFlags();
    }
  }

  /// Project the session's Undo record into presentation-only state.
  ReviewState _withUndoState(ReviewState next) =>
      next.copyWith(undoRestoresHiddenCard: _hideUndo != null);

  /// Background work (queue loads, outbox flushes) can finish after the
  /// controller is disposed; notifying then throws in debug builds. Swallow
  /// post-dispose notifications instead — the state update itself is
  /// harmless, there is just nobody left to tell.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _stepTimer?.cancel();
    _studyDayTimer?.cancel();
    _reviewSyncTimer?.cancel();
    _invalidateRatingPreview();
    _disposed = true;
    _flagNoticeTimer?.cancel();
    _authSub?.cancel();
    prefs?.removeListener(_onPrefsChanged);
    super.dispose();
  }
}

class PendingSyncException implements Exception {
  final int pendingReviews;
  final int pendingFlags;

  const PendingSyncException({
    required this.pendingReviews,
    required this.pendingFlags,
  });

  String get userMessage =>
      'Your last ${pendingReviews > 0 ? 'ratings aren’t' : 'changes aren’t'} '
      'sent yet. Connect to the internet, then sign out.';

  @override
  String toString() => userMessage;
}

/// A mark can be withdrawn by its original identity even after delivery.
class _HideUndoRecord {
  final ReviewCard card;
  final int index;
  final int queueSession;
  final String clientId;
  final bool reducedGlobalDue;
  final bool bonus;

  const _HideUndoRecord({
    required this.card,
    required this.index,
    required this.queueSession,
    required this.clientId,
    required this.reducedGlobalDue,
    required this.bonus,
  });
}

/// The pre-rating schedule and session progress. Only a review whose
/// delivery has never started can be removed from the local outbox.
class _UndoRecord {
  final List<String> addedSuggestions;
  final String clientId;
  final ReviewCard card;
  final int index;
  final int queueSession;
  final String? catchUpStream;
  // A refresh moves these on, so Undo never brings back an older queue.
  CatchUpView catchUp;
  List<ReviewCard> catchUpSourceQueue;
  DateTime? previousLastReviewedAt;
  bool previousReviewActivityKnown;
  // Undo reverses the actual count change, even after a due-time boundary or
  // when a stale aggregate was already clamped at zero.
  final bool reducedGlobalDue;
  final bool bonus;

  _UndoRecord({
    required this.addedSuggestions,
    required this.clientId,
    required this.card,
    required this.index,
    required this.queueSession,
    required this.catchUp,
    required this.catchUpStream,
    required this.catchUpSourceQueue,
    required this.previousLastReviewedAt,
    required this.previousReviewActivityKnown,
    required this.reducedGlobalDue,
    required this.bonus,
  });
}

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
    var delivered = 0;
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
      try {
        // Persist before transport. If Undo already removed it, skip this
        // stale read; otherwise this event remains replayable after any loss.
        if (eventId != null &&
            batchMarked?.contains(eventId) != true &&
            !await store.markReviewAttempted(eventId, ownerScope: ownerScope)) {
          break;
        }
        if (lease.isAndroid && !await lease.renew()) break;
        if (!ownsSession()) break;
        beforeSend?.call(eventId);
        sentIds?.add(deliveryId!);
        sending = true;
        if (lease.isAndroid) {
          await sendReviewBeforeDeadline(
            () => applyReview(entry),
            timeout,
            onAbortUnconfirmed: lease.releaseAfterAbort,
          );
        } else {
          final send = applyReview(entry);
          await (eventId == null ? send : send.timeout(timeout));
        }
        acknowledged.add(entry);
        delivered++;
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
        if (sending) sendFailure = error;
        break;
      }
    }
    if (lease.isAndroid && !await lease.renew()) return null;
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
      delivered: delivered,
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
