import 'dart:math' as math;

import 'package:fsrs/fsrs.dart';

import '../data/models.dart';

/// A previously scheduled card has stability but lacks the paired difficulty.
class MissingReviewDifficulty implements Exception {
  const MissingReviewDifficulty();
}

/// Wraps the FSRS-6 scheduler. Reconstructs a card from its cloud state, applies
/// a rating, and returns the columns to persist. FSRS is UTC-only.
class FsrsEngine {
  final DateTime Function() _clock;
  late Scheduler _scheduler;
  late List<double> _parameters;
  late double _desiredRetention;
  FsrsConfigurationStatus _configurationStatus =
      FsrsConfigurationStatus.packageDefaults;
  DateTime? _fittedAt;

  FsrsEngine({
    List<double>? parameters,
    double desiredRetention = 0.9,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _configure(
      parameters: parameters ?? defaultParameters,
      desiredRetention: desiredRetention,
    );
  }

  List<double> get parameters => List.unmodifiable(_parameters);
  double get desiredRetention => _desiredRetention;
  FsrsConfigurationStatus get configurationStatus => _configurationStatus;
  DateTime? get fittedAt => _fittedAt;

  /// Steady-state reviews/day at current stability. Mirrors fsrs 2.0.1's
  /// private Scheduler._nextInterval, without rating or mutating any card.
  double reviewsPerDay(Iterable<double> stabilities, double target) {
    final decay = -_parameters[20];
    final factor = math.pow(0.9, 1 / decay) - 1;
    final intervalFactor = math.pow(target, 1 / decay) - 1;
    var total = 0.0;
    for (final stability in stabilities) {
      if (!stability.isFinite || stability <= 0) continue;
      final days = (stability / factor * intervalFactor).round().clamp(
        1,
        _scheduler.maximumInterval,
      );
      total += 1 / days;
    }
    return total;
  }

  void configure(FsrsSettings settings) {
    if (settings.optimizerStatus == FsrsConfigurationStatus.suggested) {
      resetToDefaults(
        status: FsrsConfigurationStatus.suggested,
        fittedAt: settings.fittedAt,
      );
      return;
    }
    _configure(
      parameters: settings.parameters,
      desiredRetention: settings.desiredRetention,
    );
    _configurationStatus = FsrsConfigurationStatus.applied;
    _fittedAt = settings.fittedAt;
  }

  void resetToDefaults({
    FsrsConfigurationStatus status = FsrsConfigurationStatus.packageDefaults,
    DateTime? fittedAt,
  }) {
    _configure(parameters: defaultParameters, desiredRetention: 0.9);
    _configurationStatus = status;
    _fittedAt = fittedAt;
  }

  /// Update only the desired retention, keeping the current parameters. Used
  /// when the user changes the retention slider in settings.
  void setDesiredRetention(double desiredRetention) {
    _configure(parameters: _parameters, desiredRetention: desiredRetention);
  }

  void _configure({
    required List<double> parameters,
    required double desiredRetention,
  }) {
    if (!desiredRetention.isFinite ||
        desiredRetention <= 0 ||
        desiredRetention >= 1) {
      throw ArgumentError('desiredRetention must be between 0 and 1');
    }
    // Validate the complete replacement before publishing any of its fields.
    // A rejected fit must not poison a later retention edit or reconstruction.
    final nextParameters = List<double>.unmodifiable(parameters);
    final nextScheduler = Scheduler(
      parameters: nextParameters,
      desiredRetention: desiredRetention,
      // Recall calculates the four button previews separately, then schedules
      // the selected rating in a later call. Random fuzz therefore produced
      // five independent answers: labels could collapse or invert, and the
      // interval persisted on tap often differed from the label. Deterministic
      // FSRS intervals keep the choices ordered and make the preview truthful.
      enableFuzzing: false,
    );
    _parameters = nextParameters;
    _desiredRetention = desiredRetention;
    _scheduler = nextScheduler;
  }

  static State _stateFromInt(int s) => switch (s) {
    2 => State.review,
    3 => State.relearning,
    _ => State.learning,
  };

  static int _stateToInt(State s) => switch (s) {
    State.review => 2,
    State.relearning => 3,
    State.learning => 1,
  };

  /// Build the FSRS card. A new card (state 0, no real stability/difficulty)
  /// becomes a fresh learning card so the first review initialises it.
  Card _build(ReviewCard c, DateTime when) {
    if (c.isNew || (c.stability ?? 0) <= 0) {
      return Card(cardId: c.id, due: when);
    }
    // Learning cards can't have legitimately earned more stability than a
    // first Good press (w[2], ~3 days) plus short-term noise — Easy graduates
    // immediately, so nothing larger ever stays in learning. Rows written
    // while the pre-step-reconstruction loop compounded same-day reviews
    // carry weeks-to-months of stability, which put a graduating Good right
    // next to Hard's 10 minutes. Clamp on reconstruction; the corrected value
    // persists with the next rating, so the row heals itself.
    final learning = c.state != 2 && c.state != 3;
    final stability = learning && c.stability! > _parameters[2]
        ? _parameters[2]
        : c.stability;
    return Card(
      cardId: c.id,
      state: _stateFromInt(c.state),
      // Recall's cloud row predates fsrs.dart's transient `step` field, so a
      // card's position in the (re)learning steps must be reconstructed here.
      // Recall uses the package's single 10-minute relearning step, so step 0
      // is the exact durable reconstruction for a persisted relearning card.
      // Learning cards get their step back from the last scheduled gap — see
      // [_learningStep]; restoring them at step 0 (the package default for a
      // null step) made Good re-assign the 10-minute step forever, so a card
      // could never graduate to days except through Easy.
      step: switch (c.state) {
        3 => 0,
        2 => null,
        _ => _learningStep(c),
      },
      stability: stability,
      difficulty: c.difficulty,
      due: c.due ?? when,
      lastReview: c.lastReview,
    );
  }

  /// Reconstruct which learning step a persisted learning card sits at: the
  /// scheduler assigned `due - lastReview` when the card entered its current
  /// step, so the card is at the highest step whose delay fits in that gap
  /// (Again → 1 minute → step 0; Good/Hard past step 0 → 10 minutes → step 1).
  /// Gaps longer than every step (e.g. rows imported from desktop Anki) clamp
  /// to the final step, so Good graduates them.
  int _learningStep(ReviewCard c) {
    final due = c.due;
    final lastReview = c.lastReview;
    if (due == null || lastReview == null) return 0;
    final gap = due.difference(lastReview);
    final steps = _scheduler.learningSteps;
    var step = 0;
    for (var i = 1; i < steps.length; i++) {
      if (gap >= steps[i]) step = i;
    }
    return step;
  }

  ReviewOutcome review(ReviewCard c, Rating rating, {DateTime? now}) {
    final when = (now ?? _clock()).toUtc();
    final card = _reviewCard(c, rating, when);
    final wasReviewish = c.state == 2 || c.state == 3;
    final lapsed = rating == Rating.again && wasReviewish;
    return ReviewOutcome(
      stability: card.stability ?? 0,
      difficulty: card.difficulty ?? 0,
      due: card.due.toUtc(),
      state: _stateToInt(card.state),
      reps: c.reps + 1,
      lapses: c.lapses + (lapsed ? 1 : 0),
      reviewedAt: when,
      rating: rating.value,
    );
  }

  Card _reviewCard(ReviewCard c, Rating rating, DateTime when) {
    final restored = _build(c, when);
    if (restored.stability != null && restored.difficulty == null) {
      throw const MissingReviewDifficulty();
    }
    final result = _scheduler.reviewCard(
      restored,
      rating,
      reviewDateTime: when,
    );
    final card = result.card;
    if (card.state == State.review) {
      // tools/fsrs_optimize/README.md pins the official Python fsrs 6.1.1
      // reference. Its _next_interval uses round-to-even; Dart fsrs 2.0.1
      // rounds half days upward (2.5 -> 3 instead of 2). Match the reference
      // at ties, retaining its one-day minimum and maximum interval.
      final decay = -_parameters[20];
      final factor = math.pow(0.9, 1 / decay) - 1;
      final interval =
          (card.stability! / factor) *
          (math.pow(_desiredRetention, 1 / decay) - 1);
      final lower = interval.floor();
      final days = interval - lower == 0.5 && lower.isEven
          ? lower
          : interval.round();
      card.due = when.add(
        Duration(days: days.clamp(1, _scheduler.maximumInterval)),
      );
    }
    return card;
  }

  /// Current FSRS retrievability for presentation-only queue ranking. This
  /// delegates to the package scheduler's forgetting-curve implementation; it
  /// never mutates the card or produces a scheduling write.
  double retrievability(ReviewCard c, {DateTime? now}) {
    final when = (now ?? _clock()).toUtc();
    return _scheduler.getCardRetrievability(
      _build(c, when),
      currentDateTime: when,
    );
  }

  /// Predicted next-due for each of the four ratings (powers the button labels).
  Map<Rating, DateTime> preview(ReviewCard c, {DateTime? now}) {
    final when = (now ?? _clock()).toUtc();
    return {
      for (final r in Rating.values) r: _reviewCard(c, r, when).due.toUtc(),
    };
  }
}
