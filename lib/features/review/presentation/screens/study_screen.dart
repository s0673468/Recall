import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';
import 'package:fsrs/fsrs.dart' show Rating;

import '../../../../theme/ui_tokens.dart';
import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/recall_content_swap.dart';
import '../../../../core/widgets/recall_surfaces.dart';
import '../../application/review_controller.dart';
import '../../data/local_review_preferences.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/recall_api.dart';
import '../../domain/card_back.dart';
import '../../domain/study_day.dart';
import '../../domain/study_pace.dart';
import '../../domain/concept_attribution.dart';
import '../widgets/study_reading_action.dart';
import '../widgets/card_face.dart';
import '../widgets/rating_bar.dart';
import '../widgets/remediation_rows.dart';
import '../widgets/concept_practice.dart';

class StudyScreen extends StatelessWidget {
  final ReviewController controller;
  final RecallApi? api;
  final LocalReviewStore? store;

  /// Opens settings from the header or secondary-actions menu.
  final VoidCallback? onOpenSettings;
  final bool? nativeIos;

  const StudyScreen({
    super.key,
    required this.controller,
    this.api,
    this.store,
    this.onOpenSettings,
    this.nativeIos,
  });

  KeyEventResult _handleReviewKey(
    FocusNode node,
    KeyEvent event, {
    required bool answerShown,
    required ValueChanged<Rating> onRate,
  }) {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    // Consume held review keys without repeating an action or allowing Space
    // to scroll the study surface. Focused controls retain their own activation.
    if (event is KeyRepeatEvent &&
        node.hasPrimaryFocus &&
        const [
          LogicalKeyboardKey.space,
          LogicalKeyboardKey.digit1,
          LogicalKeyboardKey.digit2,
          LogicalKeyboardKey.digit3,
          LogicalKeyboardKey.digit4,
        ].contains(event.logicalKey)) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.space) {
      // A focused button owns Space for activation. Only the study surface
      // consumes the review shortcut, preventing the default scroll action.
      if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
      if (answerShown) {
        onRate(Rating.good);
      } else {
        controller.flip();
      }
    } else if (event.logicalKey == LogicalKeyboardKey.digit1) {
      onRate(Rating.again);
    } else if (event.logicalKey == LogicalKeyboardKey.digit2) {
      onRate(Rating.hard);
    } else if (event.logicalKey == LogicalKeyboardKey.digit3) {
      onRate(Rating.good);
    } else if (event.logicalKey == LogicalKeyboardKey.digit4) {
      onRate(Rating.easy);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  VoidCallback? _directSettings(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= HsLayout.railFrom &&
          context.findAncestorWidgetOfExactType<HouseScaffold>() != null
      ? null
      : onOpenSettings;

  Widget _withStatusHeader(BuildContext context, Widget child) {
    final open = _directSettings(context);
    if (open == null) return child;
    return Column(
      children: [
        RecallTabHeader(title: 'Study', onOpenSettings: open),
        Expanded(child: child),
      ],
    );
  }

  Widget _completed(BuildContext context, Widget child) => Column(
    children: [
      Row(
        children: [
          Expanded(child: Text('Study', style: HsType.pageTitle)),
          if (_directSettings(context) case final open?)
            RecallSettingsButton(onPressed: open),
          IconButton(
            tooltip: 'More options',
            icon: const Icon(Icons.more_horiz, size: HsHeader.iconSize),
            onPressed: () => _showStudyOptions(
              context,
              controller,
              nativeIos: nativeIos ?? recallRunsAsNativeIos(),
              onOpenSettings: onOpenSettings,
            ),
          ),
        ],
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          label:
              '${controller.state.reviewedToday} ${controller.state.reviewedToday == 1 ? 'card' : 'cards'} reviewed today',
          excludeSemantics: true,
          child: Text(
            '${controller.state.reviewedToday} done',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ),
      if (controller.flagNotice != null)
        Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            liveRegion: true,
            child: Text(
              controller.flagNotice!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: HsColors.textSecondary),
            ),
          ),
        ),
      Expanded(child: child),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.state;
        final plan = s.catchUp;
        String planLine() {
          final now = controller.clock();
          final days = plan.daysToClear(now);
          if (days == null) {
            return "${plan.dueCount} waiting · ${plan.dailyCap} a day can't keep up";
          }
          final today = StudyDay.start(now);
          final finish = today.add(Duration(days: days));
          return '${plan.dueCount} waiting · ${plan.dailyCap} a day clears it by ${HouseFormat.date(finish, now: today)}';
        }

        // Disable Undo while unavailable or completing a restore; the control
        // keeps its place so the study header never moves.
        final undoable = controller.canUndo && !controller.undoInFlight;
        final undoLabel = s.undoRestoresHiddenCard
            ? 'Undo hide'
            : 'Undo last rating';
        // Once a rating has been sent, Undo cannot bring it back. Say so in
        // place of a grey Undo arrow that looks broken. Display only: the
        // undo window itself is owned by the controller.
        final undoSavedNote =
            !undoable &&
                s.reviewedThisSession > 0 &&
                !controller.rateInFlight &&
                !controller.undoInFlight
            ? (s.pendingSync > 0
                  ? 'Saved on this phone. Only your latest ratings can be undone.'
                  : 'Saved to your account. Undo only works before a rating is sent.')
            : null;

        if (s.loading) {
          return _withStatusHeader(
            context,
            const RecallContentSwap(
              child: Center(
                key: ValueKey('study_loading'),
                child: CircularProgressIndicator(),
              ),
            ),
          );
        }
        if (s.error != null && s.queue.isEmpty) {
          return _withStatusHeader(
            context,
            RecallContentSwap(
              child: _Message(
                key: const ValueKey('study_error'),
                icon: Icons.cloud_off_outlined,
                title: 'Could not load',
                subtitle: s.error!,
                action: 'Retry',
                onAction: controller.refresh,
              ),
            ),
          );
        }
        if (s.isDone) {
          final n = s.reviewedThisSession;
          // An account without any decks has nothing to keep going with, so
          // it gets a plain empty state instead of a "Keep going" that
          // silently finds nothing.
          final noCards = s.decks.isEmpty && n == 0;
          final reviewedLine = n > 0
              ? 'Reviewed $n ${n == 1 ? 'card' : 'cards'} this session.'
                    '${s.aheadExhausted ? ' Nothing more is due in the next day.' : ''}'
              : noCards
              ? 'No cards yet. Cards you add in Anki show up here after they sync.'
              : (s.aheadExhausted
                    ? 'Nothing due now or in the next day, and no new cards left.'
                    : 'Nothing due right now.');
          final paused = s.catchUp.isActive && s.catchUp.dueCount > 0;
          // "Keep going" pulls a bonus batch (cards due in the next 24h +
          // unseen new cards). It hides once a fetch came back empty, and
          // needs a connection — the just-made ratings must sync first.
          final canKeepGoing =
              !controller.finishedCatchUp &&
              !s.aheadExhausted &&
              !s.offline &&
              !noCards;
          return _completed(
            context,
            RecallContentSwap(
              child: ListView(
                key: ValueKey(paused ? 'study_catch_up_paused' : 'study_done'),
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all((6 * HsSpace.grid)),
                children: [
                  if (paused)
                    _Message(
                      icon: Icons.check_circle_outline,
                      title: 'Session complete',
                      inList: true,
                      subtitle: planLine(),
                      announceSubtitle: true,
                      action: 'Keep going',
                      onAction: () => controller.continueCatchUp(plan),
                      // Same pair as the web: "Keep going" already loads
                      // another batch, so no Reload here.
                      secondaryAction: undoable ? undoLabel : null,
                      onSecondaryAction: undoable ? controller.undo : null,
                    )
                  else
                    _Message(
                      icon: Icons.check_circle_outline,
                      title: 'All caught up',
                      inList: true,
                      subtitle: reviewedLine,
                      announceSubtitle: true,
                      action: canKeepGoing ? 'Keep going' : 'Reload',
                      onAction: canKeepGoing
                          ? controller.keepGoing
                          : controller.refresh,
                      // A mis-tap on the session's last card lands here — keep it
                      // recoverable (undo survives until the queue is reloaded).
                      secondaryAction: undoable
                          ? undoLabel
                          : (canKeepGoing ? 'Reload' : null),
                      onSecondaryAction: undoable
                          ? controller.undo
                          : (canKeepGoing ? controller.refresh : null),
                    ),
                  if (api != null && store != null) ...[
                    const SizedBox(height: (6 * HsSpace.grid)),
                    RemediationSection(
                      api: api!,
                      store: store!,
                      revision: controller.remediationRevision,
                    ),
                    PracticeSection(
                      controller: controller,
                      api: api!,
                      now: controller.clock(),
                      refreshKey: controller.remediationRevision,
                    ),
                  ],
                ],
              ),
            ),
          );
        }

        final card = s.current!;
        const style = HsType.reading;

        String? selectedDeck;
        String? cardDeck;
        for (final deck in s.decks) {
          if (deck.deckId == s.deckFilter) selectedDeck = deck.name;
          if (deck.deckId == card.deckId) cardDeck = deck.name;
        }
        final header = _Header(
          title: selectedDeck?.replaceAll('::', ' › ') ?? 'Study',
          due: s.dueRemaining,
          neu: s.newRemaining,
          minutesLeft: StudyPace.minutesLeft(
            s.dueRemaining + s.newRemaining,
            controller.studyPace,
          ),
          session: s.reviewedThisSession,
          today: s.reviewedToday,
          offline: s.offline,
          serverError: s.serverError,
          pendingSync: s.pendingSync,
          syncErrors: s.syncErrors,
          onUndo: undoable ? controller.undo : null,
          undoSavedNote: undoSavedNote,
          notice: controller.flagNotice,
          showBack: s.showBack,
          liked: controller.currentLiked,
          onLike: controller.rateInFlight || controller.likeInFlight
              ? null
              : () => unawaited(_absorbRefusedSave(controller.toggleLike())),
          onDislike: controller.rateInFlight
              ? null
              : () => unawaited(
                  _absorbRefusedSave(controller.hideCurrent('dislike')),
                ),
          onSettings: _directSettings(context),
          onMore: () => _showStudyOptions(
            context,
            controller,
            nativeIos: nativeIos ?? recallRunsAsNativeIos(),
            onOpenSettings: onOpenSettings,
          ),
          onSession: () => _showSessionOptions(
            context,
            controller,
            nativeIos: nativeIos ?? recallRunsAsNativeIos(),
          ),
        );
        final cardPanel = _CardPanel(
          card: card,
          deckName: cardDeck?.replaceAll('::', ' › ') ?? 'Deck',
          showBack: s.showBack,
          style: style,
          readingAction:
              s.showBack &&
                  api != null &&
                  ConceptAttribution.readingPageIds(card.tags).isNotEmpty
              ? StudyReadingAction(
                  store: store,
                  api: api!,
                  tags: card.tags,
                  nativeIos: nativeIos ?? recallRunsAsNativeIos(),
                )
              : null,
        );
        // Both controls participate in layout, so the real rating buttons
        // reserve their final height at every width and text scale. Inactive
        // controls are excluded from paint, semantics, pointer and focus input.
        final intervals = s.showBack
            ? controller.previewCurrentIntervals()
            : const <Rating, Duration>{};
        void rateFromPresentation(Rating rating) {
          if (!s.showBack) return;
          unawaited(
            _absorbRefusedSave(
              controller.rate(
                rating,
                presentation: (card: card, interval: intervals[rating]),
              ),
            ),
          );
        }

        final actions = IndexedStack(
          index: s.showBack ? 1 : 0,
          alignment: Alignment.topCenter,
          children: [
            ExcludeFocus(
              excluding: s.showBack,
              child: SizedBox(
                key: const ValueKey('study_show_answer'),
                width: double.infinity,
                child: FilledButton(
                  onPressed: controller.flip,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      vertical: HsSpace.relatedLines,
                    ),
                  ),
                  child: const Text('Show answer'),
                ),
              ),
            ),
            ExcludeFocus(
              excluding: !s.showBack,
              child: RatingBar(
                key: const ValueKey('study_rating_bar'),
                onRate: rateFromPresentation,
                enabled: !controller.rateInFlight,
                intervals: intervals,
              ),
            ),
          ],
        );
        final body = LayoutBuilder(
          builder: (context, constraints) {
            // Short landscape windows need the same scrollable study surface as
            // large type; otherwise the fixed controls can squeeze the card away.
            final accessibleScroll =
                MediaQuery.textScalerOf(context).scale(1) > 1.3 ||
                constraints.maxHeight < 420;
            // A rating already waits for its durable local save. Present the
            // next question in that first frame instead of fading the entire
            // study surface out/in on every card id change.
            return accessibleScroll
                ? SingleChildScrollView(
                    key: ValueKey('study_card_${card.id}'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        if (plan.capsQueue(s.deckFilter) && plan.dueCount > 0)
                          Text(
                            planLine(),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        const SizedBox(height: (3 * HsSpace.grid)),
                        // Preserve the original reading viewport as the footer
                        // grows with accessible type.
                        SizedBox(
                          height:
                              260 +
                              MediaQuery.textScalerOf(
                                    context,
                                  ).scale(HsType.caption.fontSize!) *
                                  HsType.caption.height! +
                              HsSpace.panelPadding * 2 +
                              HsStroke.rule,
                          child: cardPanel,
                        ),
                        const SizedBox(height: HsSpace.titleToContent),
                        actions,
                        const SizedBox(height: (3 * HsSpace.grid)),
                      ],
                    ),
                  )
                : Column(
                    key: ValueKey('study_card_${card.id}'),
                    children: [
                      header,
                      if (plan.capsQueue(s.deckFilter) && plan.dueCount > 0)
                        Text(
                          planLine(),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      const SizedBox(height: (3 * HsSpace.grid)),
                      Expanded(child: cardPanel),
                      const SizedBox(height: HsSpace.titleToContent),
                      actions,
                      const SizedBox(height: (3 * HsSpace.grid)),
                    ],
                  );
          },
        );
        return Focus(
          autofocus: true,
          onKeyEvent: (node, event) => _handleReviewKey(
            node,
            event,
            answerShown: s.showBack,
            onRate: rateFromPresentation,
          ),
          child: Builder(
            builder: (focusContext) => Listener(
              behavior: HitTestBehavior.opaque,
              // Reading owns keyboard focus while it is being used. A click
              // back into Study restores its shortcuts without revealing.
              // Web text fields unfocus on pointer-down outside their input.
              // Restore Study afterward so that action cannot steal it back.
              onPointerUp: (_) => Focus.of(focusContext).requestFocus(),
              child: body,
            ),
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final String title;
  final int due;
  final int neu;

  /// "about 6 min" from his own recent pace; null shows nothing.
  final String? minutesLeft;
  final int session;
  final int today;
  final bool offline;

  /// With [offline]: the server answered with an error, so the saved queue is
  /// labelled as such rather than as offline.
  final bool serverError;
  final int pendingSync;
  final int syncErrors;
  final VoidCallback? onUndo;

  /// When set, the last rating is already saved and cannot be undone; the
  /// Undo slot shows a saved mark that explains this on tap.
  final String? undoSavedNote;
  final bool showBack;
  final VoidCallback? onDislike;
  final VoidCallback? onLike;
  final bool liked;
  final String? notice;
  final VoidCallback onMore;
  final VoidCallback? onSettings;
  final VoidCallback onSession;
  const _Header({
    required this.title,
    required this.due,
    required this.neu,
    this.minutesLeft,
    required this.session,
    required this.today,
    required this.offline,
    required this.pendingSync,
    required this.onMore,
    this.onSettings,
    this.syncErrors = 0,
    this.serverError = false,
    required this.onSession,
    required this.showBack,
    this.onUndo,
    this.undoSavedNote,
    this.onDislike,
    this.onLike,
    this.liked = false,
    this.notice,
  });

  /// Permanently refused reviews stay queued, so they are split out instead of
  /// claiming to sync forever.
  String get _onlineSyncLine {
    final syncing = pendingSync - syncErrors;
    return [
      if (syncing > 0) '$syncing syncing',
      if (syncErrors > 0) '$syncErrors couldn’t sync',
    ].join(' · ');
  }

  String get offlineLabel => serverError ? 'Server error' : 'Offline';

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      LayoutBuilder(
        builder: (context, constraints) {
          // One row when the title fits beside the five action slots; a
          // long deck title or large text moves the actions under it.
          final textScaler = MediaQuery.textScalerOf(context);
          final titlePainter = TextPainter(
            text: TextSpan(text: title, style: HsType.pageTitle),
            textDirection: Directionality.of(context),
            textScaler: textScaler,
            maxLines: 1,
          )..layout();
          final titleWidth = titlePainter.width;
          titlePainter.dispose();
          final actionsWidth =
              HsLayout.touchTarget * (onSettings == null ? 4 : 5);
          final stackActions =
              titleWidth + (2 * HsSpace.grid) + actionsWidth >
                  constraints.maxWidth ||
              textScaler.scale(1) > 1.3;
          final heading = Text(
            key: const Key('recall_study_title'),
            title,
            style: HsType.pageTitle,
          );
          const undoOrder = NumericFocusOrder(0);
          const menuOrder = NumericFocusOrder(3);
          final savedNote = onUndo == null ? undoSavedNote : null;
          final undo = FocusTraversalOrder(
            order: undoOrder,
            child: savedNote == null
                ? IconButton(
                    key: const Key('recall_study_undo'),
                    tooltip: 'Undo',
                    icon: const Icon(Icons.undo, size: HsHeader.iconSize),
                    onPressed: onUndo,
                  )
                : Tooltip(
                    key: const Key('recall_study_undo_saved'),
                    message: savedNote,
                    triggerMode: TooltipTriggerMode.tap,
                    showDuration: const Duration(seconds: 4),
                    child: Semantics(
                      label: 'Last rating saved. $savedNote',
                      excludeSemantics: true,
                      child: IconButton(
                        key: const Key('recall_study_undo'),
                        icon: const Icon(
                          Icons.cloud_done_outlined,
                          size: HsHeader.iconSize,
                        ),
                        disabledColor: HsColors.textMuted,
                        onPressed: null,
                      ),
                    ),
                  ),
          );
          final menu = FocusTraversalOrder(
            order: menuOrder,
            child: IconButton(
              tooltip: 'More options',
              icon: const Icon(Icons.more_horiz, size: HsHeader.iconSize),
              onPressed: onMore,
            ),
          );
          final flagActions = [
            IconButton(
              key: const Key('recall_flag_like'),
              tooltip: 'Like it · keep this style',
              isSelected: liked,
              icon: const Icon(
                Icons.thumb_up_outlined,
                size: HsHeader.iconSize,
              ),
              selectedIcon: const Icon(
                Icons.thumb_up,
                size: HsHeader.iconSize,
                color: HsColors.accent,
              ),
              onPressed: onLike,
            ),
            IconButton(
              key: const Key('recall_flag_dislike'),
              tooltip: 'Don’t like it · hide until Sunday review',
              icon: const Icon(
                Icons.thumb_down_outlined,
                size: HsHeader.iconSize,
              ),
              onPressed: onDislike,
            ),
          ];
          final settings = onSettings == null
              ? null
              : FocusTraversalOrder(
                  order: const NumericFocusOrder(4),
                  child: RecallSettingsButton(onPressed: onSettings!),
                );
          final actions = [
            // Keep the title width fixed so it can't rewrap and move Undo
            // when the answer makes the feedback buttons available.
            for (final (index, flag) in flagActions.indexed)
              SizedBox.square(
                dimension: HsLayout.touchTarget,
                child: showBack
                    ? FocusTraversalOrder(
                        order: NumericFocusOrder(index + 1.0),
                        child: flag,
                      )
                    : null,
              ),
            undo,
            menu,
          ];
          return FocusTraversalGroup(
            policy: OrderedTraversalPolicy(),
            child: stackActions
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      heading,
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (settings != null) ...[settings, const Spacer()],
                          ...actions,
                        ],
                      ),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: heading),
                      // Settings sits beside the menu, as on the done
                      // screen, so it never floats between empty slots.
                      ...actions.take(actions.length - 1),
                      ?settings,
                      actions.last,
                    ],
                  ),
          );
        },
      ),
      Row(
        key: const Key('recall_queue_strip'),
        children: [
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: 'Session options',
                child: TextButton.icon(
                  onPressed: onSession,
                  icon: const Icon(
                    Icons.keyboard_arrow_down,
                    size: HsHeader.iconSize,
                  ),
                  iconAlignment: IconAlignment.end,
                  label: Text(
                    HouseFormat.facts([
                      HouseFormat.count(due, unit: 'due'),
                      HouseFormat.count(neu, unit: 'new'),
                      ?minutesLeft,
                    ]),
                    style: HsType.caption.copyWith(
                      color: HsColors.textSecondary,
                    ),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: HsColors.textSecondary,
                    minimumSize: const Size(0, HsLayout.touchTarget),
                    padding: const EdgeInsets.symmetric(
                      vertical: HsSpace.relatedLines,
                      horizontal: 0,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: HsSpace.relatedLines),
          Flexible(
            child: Align(
              alignment: Alignment.centerRight,
              child: Semantics(
                // Preserve session feedback for ratings/Undo; expose the
                // durable daily total as its own accessible metric below.
                liveRegion: true,
                label:
                    '$session ${session == 1 ? 'card' : 'cards'} reviewed this session',
                container: true,
                explicitChildNodes: true,
                child: Semantics(
                  label:
                      '$today ${today == 1 ? 'card' : 'cards'} reviewed today',
                  excludeSemantics: true,
                  child: Text(
                    '$today done',
                    textAlign: TextAlign.end,
                    style: HsType.caption,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      // Blank caption lines reserve the slot with the same font metrics as
      // feedback. Large type gets two lines; unusually long feedback remains
      // scrollable instead of truncating or displacing the card.
      Padding(
        padding: const EdgeInsets.only(bottom: HsSpace.relatedLines),
        child: Stack(
          children: [
            Text(
              MediaQuery.textScalerOf(context).scale(1) > 1.3 ? '\n' : '',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: HsColors.textSecondary),
            ),
            Positioned.fill(
              child: SingleChildScrollView(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    notice ??
                        (offline
                            ? (pendingSync > 0
                                  ? '$offlineLabel · $pendingSync waiting to sync'
                                  : offlineLabel)
                            : (pendingSync > 0 ? _onlineSyncLine : '')),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: HsColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

Future<String?> _studySheet(
  BuildContext context, {
  required bool nativeIos,
  required String title,
  String? message,
  required List<({String value, String label, IconData icon})> actions,
}) {
  if (nativeIos) {
    return showCupertinoModalPopup<String>(
      context: context,
      builder: (sheetContext) => CupertinoTheme(
        data: CupertinoTheme.of(
          context,
        ).copyWith(brightness: Brightness.dark, primaryColor: HsColors.accent),
        child: CupertinoActionSheet(
          title: Text(title),
          message: message == null ? null : Text(message),
          actions: [
            for (final action in actions)
              CupertinoActionSheetAction(
                onPressed: () => Navigator.pop(sheetContext, action.value),
                child: Text(action.label),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(sheetContext),
            child: const Text('Cancel'),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<String>(
    context: context,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: HouseMotion.slow,
            reverseDuration: HouseMotion.base,
          ),
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .8,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              recallPageMargin(context),
              0,
              recallPageMargin(context),
              HsSpace.titleToContent,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleLarge),
                if (message != null)
                  Padding(
                    padding: const EdgeInsets.only(
                      top: HsSpace.relatedLines,
                      bottom: HsSpace.relatedLines,
                    ),
                    child: Text(
                      message,
                      style: const TextStyle(color: HsColors.textSecondary),
                    ),
                  ),
                const SizedBox(height: HsSpace.relatedLines),
                for (final action in actions)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    minTileHeight: HsLayout.touchTarget,
                    leading: Icon(
                      action.icon,
                      size: HsHeader.iconSize,
                      color: HsColors.textMuted,
                    ),
                    title: Text(action.label),
                    onTap: () => Navigator.pop(sheetContext, action.value),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(sheetContext),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _showStudyOptions(
  BuildContext context,
  ReviewController controller, {
  required bool nativeIos,
  VoidCallback? onOpenSettings,
}) async {
  final cardId = controller.state.current?.id;
  final choice = await _studySheet(
    context,
    nativeIos: nativeIos,
    title: 'Options',
    actions: [
      (value: 'session', label: 'Session options', icon: Icons.tune),
      if (cardId != null)
        (value: 'flag', label: 'Flag card', icon: Icons.flag_outlined),
      if (onOpenSettings != null)
        (value: 'settings', label: 'Settings', icon: Icons.settings_outlined),
    ],
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'session':
      await _showSessionOptions(context, controller, nativeIos: nativeIos);
    case 'flag':
      if (cardId != null && controller.state.current?.id == cardId) {
        _showFlagSheet(context, controller, cardId, nativeIos: nativeIos);
      }
    case 'settings':
      onOpenSettings?.call();
  }
}

Future<void> _showSessionOptions(
  BuildContext context,
  ReviewController controller, {
  required bool nativeIos,
}) async {
  final state = controller.state;
  final plan = state.catchUp;
  final choice = await _studySheet(
    context,
    nativeIos: nativeIos,
    title: 'Your session',
    message: plan.capsQueue(state.deckFilter)
        ? 'Catch-up · ${plan.remainingToday} cards left today.'
        : '${state.dueRemaining} due cards · ${state.newRemaining} new',
    actions: [
      if (plan.isEligible && !plan.isActive)
        (
          value: 'catchup',
          label: 'Start catch-up',
          icon: Icons.play_arrow_outlined,
        ),
      if (plan.capsQueue(state.deckFilter) || plan.isEligible)
        (
          value: 'all',
          label: 'Review all due cards',
          icon: Icons.all_inclusive,
        ),
    ],
  );
  if (!context.mounted) return;
  if (choice == 'catchup') await controller.startCatchUp();
  if (choice == 'all') await controller.showAll();
}

class _CardPanel extends StatelessWidget {
  final ReviewCard card;
  final String deckName;
  final bool showBack;
  final TextStyle style;
  final Widget? readingAction;
  const _CardPanel({
    required this.card,
    required this.deckName,
    required this.showBack,
    required this.style,
    this.readingAction,
  });

  Widget _answer(BuildContext context) {
    final secondary = Theme.of(context).textTheme.titleLarge!.copyWith(
      color: HsColors.textSecondary,
      height: 1.6,
      fontWeight: FontWeight.w400,
    );
    Widget face(
      String html,
      String suffix,
      TextStyle textStyle, {
      bool svg = false,
    }) => CardFace(
      html: html,
      hasLatex: card.hasLatex,
      latexSvg: svg ? card.latexSvg : null,
      cacheKey: '${card.id}:back$suffix',
      selectable: false,
      textAlign: TextAlign.start,
      style: textStyle,
      revealCloze: true,
    );
    final parts = splitCardBack(card.back);
    if (parts == null) return face(card.back, '', secondary, svg: true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        face(parts.answer, ':answer', style),
        const SizedBox(height: HsSpace.titleToContent),
        face(parts.anchor, ':anchor', secondary),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return HousePanel(
      key: const Key('recall_study_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              key: ValueKey('study_content_${card.id}'),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  CardFace(
                    html: card.front,
                    textAlign: TextAlign.start,
                    hasLatex: card.hasLatex,
                    latexSvg: card.latexSvg,
                    cacheKey: '${card.id}:front',
                    style: style,
                    selectable: false,
                    // The deleted answers live in the front's {{cN::…}} markup, so the
                    // front itself fills them in on flip (the back is the extra field
                    // and is often just a summary). A no-op for non-cloze fronts.
                    revealCloze: showBack,
                  ),
                  if (showBack)
                    Column(
                      key: ValueKey('study_answer_${card.id}'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Padding(
                          padding: EdgeInsets.symmetric(
                            vertical: (6 * HsSpace.grid),
                          ),
                          child: Divider(color: HsColors.rule, height: 1),
                        ),
                        _answer(context),
                        ?readingAction,
                      ],
                    ),
                  const SizedBox(height: (3 * HsSpace.grid)),
                ],
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: (3 * HsSpace.grid)),
            child: Divider(color: HsColors.rule, height: 1),
          ),
          DefaultTextStyle(
            style: Theme.of(
              context,
            ).textTheme.bodySmall!.copyWith(color: HsColors.textMuted),
            child: Row(
              key: const Key('recall_study_card_footer'),
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Text(deckName, maxLines: 1),
                  ),
                ),
                const SizedBox(width: HsSpace.titleToContent),
                Text(card.isNew ? 'New' : 'Review'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The four flag reasons, in display order. The `reason` value maps to the
/// note_flags CHECK constraint; the `label` is the sheet's tap target.
const List<({String reason, String label})> _flagOptions = [
  (reason: 'wrong', label: 'Wrong'),
  (reason: 'confusing', label: 'Confusing'),
  (reason: 'too_long', label: 'Too long'),
  (reason: 'duplicate', label: 'Duplicate'),
  (reason: 'delete', label: 'Flag for deletion'),
];

/// The controller reports an unsaved action through the header notice and
/// then rethrows it for its callers. A gesture only has to absorb it, so the
/// card stays answerable and no unhandled error escapes.
Future<void> _absorbRefusedSave(Future<void> action) async {
  try {
    await action;
  } on LocalOutboxWriteException {
    // Shown as the study header notice; nothing was saved.
  } on LocalPreferenceWriteNotCommitted {
    // Shown as the study header notice; nothing was saved.
  } on StudyActionNotSavedException {
    // Shown as the study header notice; native truth holds nothing.
  } on StudyActionUnconfirmedException {
    // Shown as the study header notice; a redo cannot save it twice.
  }
}

/// A platform-appropriate sheet listing the flag reasons: Cupertino actions on
/// native iOS, the existing Material bottom sheet on web. Selecting one
/// enqueues the flag (durable, offline-safe), dismisses the sheet, and shows a
/// brief inline confirmation in the header. The deletion flag also hides the
/// card until weekly review and can be undone. Cancel enqueues nothing.
void _showFlagSheet(
  BuildContext context,
  ReviewController controller,
  int cardId, {
  required bool nativeIos,
}) {
  var submitting = false;
  Future<void> selectReason(BuildContext sheetContext, String reason) async {
    if (submitting) return;
    submitting = true;
    // Capture the navigator pre-await — using sheetContext across the gap
    // trips use_build_context_synchronously. The confirmation is the header's
    // inline notice, shown once the flag is durably queued.
    final navigator = Navigator.of(sheetContext);
    final route = ModalRoute.of(sheetContext);
    try {
      if (controller.state.current?.id == cardId) {
        await _absorbRefusedSave(
          reason == 'delete'
              ? controller.hideCurrent(reason)
              : controller.flag(reason),
        );
      }
      // Cancel, Back or a swipe may already have dismissed this sheet while
      // storage was busy. Never pop the study route underneath it.
      if (route?.isCurrent == true) navigator.pop();
    } finally {
      submitting = false;
    }
  }

  if (nativeIos) {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => CupertinoTheme(
        data: CupertinoTheme.of(context).copyWith(
          brightness: Brightness.dark,
          primaryColor: Theme.of(context).colorScheme.primary,
          barBackgroundColor: HsColors.panel.withValues(alpha: 0.82),
        ),
        child: CupertinoActionSheet(
          title: const Text('Flag this card'),
          actions: [
            for (final option in _flagOptions)
              CupertinoActionSheetAction(
                onPressed: () => selectReason(sheetContext, option.reason),
                child: Text(option.label),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(sheetContext).pop(),
            child: const Text('Cancel'),
          ),
        ),
      ),
    );
    return;
  }

  showModalBottomSheet<void>(
    context: context,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: HouseMotion.slow,
            reverseDuration: HouseMotion.base,
          ),
    backgroundColor: HsColors.panel,
    showDragHandle: true,
    builder: (sheetContext) {
      // Scrollable + compact so the sheet fits small screens/landscape and
      // never overflows; on a phone all options show without scrolling.
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  (6 * HsSpace.grid),
                  0,
                  (6 * HsSpace.grid),
                  HsSpace.relatedLines,
                ),
                child: Text(
                  'Flag this card',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: HsColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final option in _flagOptions)
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.standard,
                  minTileHeight: 48,
                  leading: const Icon(
                    Icons.flag_outlined,
                    size: HsHeader.iconSize,
                    color: HsColors.textSecondary,
                  ),
                  title: Text(
                    option.label,
                    style: const TextStyle(color: HsColors.textPrimary),
                  ),
                  onTap: () {
                    // The confirmation is a durability promise: a PWA can be
                    // backgrounded/killed the moment the user sees it, so the
                    // local enqueue must complete BEFORE we confirm. flag()
                    // awaits only the SharedPreferences write (fast); the
                    // network flush stays fire-and-forget inside it.
                    selectReason(sheetContext, option.reason);
                  },
                ),
              ListTile(
                dense: true,
                visualDensity: VisualDensity.standard,
                minTileHeight: 48,
                title: const Text(
                  'Cancel',
                  style: TextStyle(color: HsColors.textMuted),
                ),
                onTap: () => Navigator.of(sheetContext).pop(),
              ),
              const SizedBox(height: HsSpace.relatedLines),
            ],
          ),
        ),
      );
    },
  );
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool announceSubtitle;
  final String? action;
  final VoidCallback? onAction;
  final String? secondaryAction;
  final VoidCallback? onSecondaryAction;

  /// Inside the finished-session list the panel takes the list's width, so it
  /// lines up with the Reread and practice rows below it.
  final bool inList;
  const _Message({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.announceSubtitle = false,
    this.action,
    this.onAction,
    this.secondaryAction,
    this.onSecondaryAction,
    this.inList = false,
  });

  @override
  Widget build(BuildContext context) {
    final panel = HousePanel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: HsHeader.iconSize, color: HsColors.textSecondary),
          const SizedBox(height: HsSpace.titleToContent),
          Text(title, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: (3 * HsSpace.grid)),
          Semantics(
            liveRegion: announceSubtitle,
            child: Text(
              subtitle,
              style: const TextStyle(color: HsColors.textMuted),
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: (6 * HsSpace.grid)),
            FilledButton(onPressed: onAction, child: Text(action!)),
          ],
          if (secondaryAction != null) ...[
            const SizedBox(height: (3 * HsSpace.grid)),
            if (secondaryAction == 'Reload')
              OutlinedButton.icon(
                onPressed: onSecondaryAction,
                icon: const Icon(Icons.refresh),
                label: Text(secondaryAction!),
              )
            else
              TextButton(
                onPressed: onSecondaryAction,
                child: Text(
                  secondaryAction!,
                  style: const TextStyle(color: HsColors.textMuted),
                ),
              ),
          ],
        ],
      ),
    );
    if (inList) return panel;
    return Center(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all((6 * HsSpace.grid)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: panel,
          ),
        ),
      ),
    );
  }
}
