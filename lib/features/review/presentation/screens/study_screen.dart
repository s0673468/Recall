import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_edges.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../core/widgets/book/book_sheet.dart';
import '../../../../core/widgets/book/dog_ear.dart';
import '../../../../core/widgets/book/keeps_place.dart';
import '../../../../core/widgets/book/page_turn.dart';
import '../../../../core/widgets/book/tailpiece.dart';
import '../../../../core/widgets/book/unfold.dart';
import '../../../../core/widgets/frame/app_frame.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/review_controller.dart';
import '../../application/review_state.dart';
import '../../data/local_review_preferences.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/recall_api.dart';
import '../../domain/concept_attribution.dart';
import '../../domain/stats_models.dart';
import '../../domain/study_day.dart';
import '../widgets/card_text.dart';
import '../widgets/recall_head.dart';
import '../widgets/remediation_rows.dart';
import '../widgets/study_pad.dart';
import '../widgets/study_reading_action.dart';
import 'primer_screen.dart';

/// The open page: a question, its answer, and the one main button. A session
/// is a run of pages that ends on one that says so.
class StudyScreen extends StatefulWidget {
  final ReviewController controller;
  final RecallApi? api;
  final LocalReviewStore? store;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onChooseDeck;
  final bool? nativeIos;

  const StudyScreen({
    super.key,
    required this.controller,
    this.api,
    this.store,
    this.onOpenSettings,
    this.onChooseDeck,
    this.nativeIos,
  });

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

final _imageTag = RegExp(r'<\s*img\b', caseSensitive: false);

class _StudyScreenState extends State<StudyScreen> {
  /// The link under the answer on the page now open. The page being turned
  /// away still holds its own, so every page gets a new one.
  ({Object page, GlobalKey<StudyReadingActionState> key})? _reading;
  final _explainerScroll = ScrollController();
  final _waitingScroll = ScrollController();
  final _pad = GlobalKey<StudyPadState>();
  final _keys = FocusNode(debugLabel: 'Study keys');
  bool _here = true;

  /// The page beside the card on a spread, and the card it was opened from.
  ({int cardId, ConceptPage page, List<ConceptNodeInfo> nodes})? _beside;

  /// How the page now leaving goes, and what is on screen.
  Turning _turning = Turning.on;
  Object? _shown;

  /// The deck on screen. Another one is another book: its first page is simply
  /// there when the list of decks has gone.
  int? _deck;

  /// Whether the last card left the book instead of turning over, so Undo puts
  /// it back the way it went.
  bool _taken = false;

  /// Cards whose corner he folded today.
  final _folded = <int>{};

  /// The key he pressed last. The next one grows out of it.
  Rating _rated = Rating.good;

  ReviewController get controller => widget.controller;
  bool get _nativeIos => widget.nativeIos ?? recallRunsAsNativeIos();
  bool get _undoable => controller.canUndo && !controller.undoInFlight;

  // Only the shortcut handler and a visible explainer depend on the
  // current tab. Leave the typeset question alone when changing tabs.
  Widget _place({required bool reading, required Widget child}) => Builder(
    builder: (context) {
      final here = (AppPlace.maybeOf(context) ?? 0) == 0;
      if (here && !_here) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _here) _keys.requestFocus();
        });
      }
      _here = here;
      return PopScope(
        canPop: !(reading && here),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && reading && here) _closeBeside();
        },
        child: child,
      );
    },
  );

  @override
  void dispose() {
    _explainerScroll.dispose();
    _waitingScroll.dispose();
    _keys.dispose();
    super.dispose();
  }

  void _undo() {
    if (!_undoable) return;
    _turning = _taken ? Turning.lay : Turning.undo;
    _taken = false;
    unawaited(controller.undo());
  }

  void _rate(ReviewCard card, Map<Rating, Duration> intervals, Rating rating) {
    if (!controller.state.showBack) return;
    _turning = rating == Rating.again ? Turning.again : Turning.on;
    _taken = false;
    _rated = rating;
    unawaited(
      _absorbRefusedSave(
        controller.rate(
          rating,
          presentation: (card: card, interval: intervals[rating]),
        ),
      ),
    );
  }

  void _closeBeside() => setState(() => _beside = null);

  void _scrollBeside() {
    if (!_explainerScroll.hasClients) return;
    final position = _explainerScroll.position;
    final target = (position.pixels + position.viewportDimension * .85).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (HouseMotion.isDisabled(context)) return position.jumpTo(target);
    unawaited(
      position.animateTo(
        target,
        duration: HouseMotion.base,
        curve: HouseMotion.standard,
      ),
    );
  }

  static final _held = {
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
  };

  static final _ratings = {
    LogicalKeyboardKey.digit1: Rating.again,
    LogicalKeyboardKey.digit2: Rating.hard,
    LogicalKeyboardKey.digit3: Rating.good,
    LogicalKeyboardKey.digit4: Rating.easy,
  };

  KeyEventResult _onKey(
    FocusNode node,
    KeyEvent event, {
    required bool reading,
    required bool revealed,
    required ValueChanged<Rating>? onRate,
  }) {
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      if (event is! KeyDownEvent ||
          key != LogicalKeyboardKey.keyZ ||
          keyboard.isShiftPressed ||
          keyboard.isAltPressed ||
          !_undoable) {
        return KeyEventResult.ignored;
      }
      _undo();
      return KeyEventResult.handled;
    }
    if (keyboard.isAltPressed || keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    // Consume held review keys without repeating an action or allowing Space
    // to scroll the study surface. Focused controls retain their own activation.
    if (event is KeyRepeatEvent &&
        node.hasPrimaryFocus &&
        _held.contains(key)) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.keyU && _undoable) {
      _undo();
      return KeyEventResult.handled;
    }
    if (onRate == null) return KeyEventResult.ignored;
    // [revealed] is what the page shows. A key that comes before the answer is
    // drawn belongs to the question, so it can never rate what he hasn't seen.
    final waiting = controller.state.showBack != revealed;
    if (key == LogicalKeyboardKey.space) {
      // A focused button owns Space for activation. Only the study surface
      // consumes the review shortcut, preventing the default scroll action.
      if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
      if (waiting) return KeyEventResult.handled;
      if (reading) {
        _scrollBeside();
      } else if (revealed) {
        // The second press of a slow double one was not meant as Good.
        if (_pad.currentState?.settling ?? false) return KeyEventResult.handled;
        onRate(Rating.good);
      } else {
        controller.flip();
      }
    } else if (_ratings[key] case final rating?) {
      if (!waiting) onRate(rating);
    } else if (key == LogicalKeyboardKey.keyR && revealed) {
      _reading?.key.currentState?.openFirst();
    } else if (key == LogicalKeyboardKey.escape && reading) {
      _closeBeside();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _showMenu(BuildContext button) async {
    final state = controller.state;
    final cardId = state.current?.id;
    final plan = state.catchUp;
    String? deck;
    for (final row in state.decks) {
      if (row.deckId == state.deckFilter) deck = row.name.split('::').last;
    }
    final choice = await showBookSheet(
      context,
      under: button,
      groups: [
        [
          if (cardId != null) ...[
            if (state.showBack) ...[
              (
                value: 'like',
                label: controller.currentLiked
                    ? 'You like this card'
                    : 'Like this card',
              ),
              (value: 'dislike', label: 'Hide it until Sunday'),
            ],
            (value: 'flag', label: 'Something’s wrong with it'),
          ],
        ],
        [
          if (widget.onChooseDeck != null)
            (
              value: 'deck',
              label: deck == null ? 'Choose a deck' : 'Deck: $deck',
            ),
          if (plan.isEligible && !plan.isActive)
            (value: 'catchup', label: 'Start catch-up'),
          if (plan.isActive || plan.isEligible)
            (value: 'all', label: 'Review all due cards'),
          (value: 'refresh', label: 'Refresh'),
          if (widget.onOpenSettings != null)
            (value: 'settings', label: 'Settings'),
        ],
      ],
    );
    if (!mounted) return;
    final sameCard = cardId != null && controller.state.current?.id == cardId;
    switch (choice) {
      case 'like' when sameCard:
        await _absorbRefusedSave(controller.toggleLike());
      case 'dislike' when sameCard:
        await _takeOut('dislike');
      case 'flag' when sameCard:
        if (button.mounted) await _showFlagSheet(cardId, button);
      case 'deck':
        widget.onChooseDeck?.call();
      case 'refresh':
        await controller.refresh();
      case 'catchup':
        await controller.startCatchUp();
      case 'all':
        await controller.showAll();
      case 'settings':
        widget.onOpenSettings?.call();
    }
  }

  /// Choosing a reason saves it on the device first and only then says so, in
  /// the notice line. Putting the sheet away saves nothing.
  Future<void> _showFlagSheet(int cardId, BuildContext button) async {
    final reason = await showBookSheet(
      context,
      under: button,
      title: 'What’s wrong with this card?',
      groups: const [_flagReasons],
    );
    if (!mounted || reason == null) return;
    if (controller.state.current?.id != cardId) return;
    if (reason == 'delete') return _takeOut(reason);
    await _absorbRefusedSave(() async {
      await controller.flag(reason);
      if (mounted) setState(() => _folded.add(cardId));
    }());
  }

  /// The card leaves the book: its page is drawn out, not turned over.
  Future<void> _takeOut(String reason) {
    _turning = Turning.lift;
    _taken = true;
    return _absorbRefusedSave(controller.hideCurrent(reason));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = controller.state;
      final card = s.loading || (s.error != null && s.queue.isEmpty)
          ? null
          : s.current;
      final intervals = card != null && s.showBack
          ? controller.previewCurrentIntervals()
          : const <Rating, Duration>{};
      if (_beside != null && (_beside!.cardId != card?.id || !s.showBack)) {
        _beside = null;
      }
      final spread = BookLayout.isSpread(context);
      final reading = spread && _beside != null;
      void rate(Rating rating) => _rate(card!, intervals, rating);

      final (:turn, :page, :pad) = s.loading
          ? (
              turn: 'loading' as Object,
              page: const _Opening(key: ValueKey('study_loading')) as Widget,
              pad: null,
            )
          : s.error != null && s.queue.isEmpty
          ? _error(s.error!)
          : card == null
          ? _end(s)
          : _session(s, card, spread: spread, onRate: rate);
      final notice = controller.flagNotice;
      // Cards that arrive are simply there. Only a page he had can turn.
      final newDeck = _shown != null && s.deckFilter != _deck;
      _deck = s.deckFilter;
      final turning = turn == 'loading' || _shown == 'loading' || newDeck
          ? Turning.still
          : card == null && _turning != Turning.lift
          ? Turning.on
          : _turning;
      _shown = turn;

      final canPrepare =
          !reading && card != null && s.showBack && s.remaining > 1;
      return _place(
        reading: reading,
        child: Focus(
          focusNode: _keys,
          autofocus: true,
          // It listens for keys but is no control, so it gets no ring.
          skipTraversal: true,
          onKeyEvent: (node, event) => _onKey(
            node,
            event,
            reading: reading,
            revealed: s.showBack,
            onRate: card == null ? null : rate,
          ),
          child: Builder(
            builder: (focusContext) => Listener(
              behavior: HitTestBehavior.opaque,
              // A click back into Study restores its shortcuts without
              // revealing. Web text fields unfocus on pointer-down outside
              // their input, so take focus afterward.
              onPointerUp: (_) => Focus.of(focusContext).requestFocus(),
              child: Column(
                children: [
                  RecallHead(
                    controller: controller,
                    onUndo: _undoable ? _undo : null,
                    onMenu: _showMenu,
                  ),
                  Expanded(
                    child: _Spread(
                      fold: spread && card != null,
                      spread: spread,
                      page: Builder(
                        builder: (context) => PageTurn(
                          pageKey: turn,
                          next:
                              canPrepare &&
                                  (AppPlace.maybeOf(context) ?? 0) == 0
                              ? _next(s, spread)
                              : null,
                          turning: turning,
                          facing: spread,
                          // He sees it go once the menu is off the page.
                          wait: turning == Turning.lift
                              ? const Duration(milliseconds: 220)
                              : Duration.zero,
                          child: page,
                        ),
                      ),
                      foot: [if (notice != null) _Notice(notice), ?pad],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  // Prepare the question only. Media and reading links must never start a
  // request for a card the person may not actually reach.
  ({Object key, Widget child})? _next(ReviewState s, bool spread) {
    final card = s.queue[s.index + 1];
    if (_imageTag.hasMatch(card.front) || card.latexSvg != null) return null;
    return (
      key: (card.id, s.reviewedThisSession + 1),
      child: _CardPage(
        key: ValueKey('study_card_${card.id}'),
        card: card,
        showBack: false,
        spread: spread,
        waitingScroll: _waitingScroll,
      ),
    );
  }

  _Page _session(
    ReviewState s,
    ReviewCard card, {
    required bool spread,
    required ValueChanged<Rating> onRate,
  }) {
    final turn = (card.id, s.reviewedThisSession);
    if (_reading?.page != turn) _reading = (page: turn, key: GlobalKey());
    final linked =
        s.showBack &&
        widget.api != null &&
        ConceptAttribution.readingPageIds(card.tags).isNotEmpty;
    return (
      turn: turn,
      page: _CardPage(
        key: ValueKey('study_card_${card.id}'),
        card: card,
        showBack: s.showBack,
        spread: spread,
        folded: _folded.contains(card.id),
        beside: _beside == null
            ? null
            : PrimerContent(
                page: _beside!.page,
                conceptNodes: _beside!.nodes,
                controller: _explainerScroll,
                facing: true,
                onClose: _closeBeside,
              ),
        readingAction: !linked
            ? null
            : StudyReadingAction(
                key: _reading!.key,
                store: widget.store,
                api: widget.api!,
                tags: card.tags,
                nativeIos: _nativeIos,
                onOpen: !spread
                    ? null
                    : (page, nodes) => setState(
                        () => _beside = (
                          cardId: card.id,
                          page: page,
                          nodes: nodes,
                        ),
                      ),
              ),
      ),
      pad: StudyPad(
        key: _pad,
        revealed: s.showBack,
        rated: _rated,
        enabled: !controller.rateInFlight,
        onReveal: controller.flip,
        onRate: onRate,
      ),
    );
  }

  /// One key that is not about a card: go on, or try again.
  StudyPad _key(String label, VoidCallback onPressed) => StudyPad(
    key: _pad,
    label: label,
    revealed: false,
    enabled: true,
    onReveal: onPressed,
    onRate: (_) {},
  );

  _Page _error(String message) => (
    turn: 'error',
    page: _Statement(
      key: const ValueKey('study_error'),
      title: 'Couldn’t load your cards.',
      children: [Text(message, style: RecallType.say(context.palette.soft))],
    ),
    pad: _key('Try again', controller.refresh),
  );

  _Page _end(ReviewState s) {
    // An account without any decks has nothing to keep going with, so it gets
    // a plain empty state instead of a key that silently finds nothing.
    final noCards = s.decks.isEmpty && s.reviewedThisSession == 0;
    final paused = s.catchUp.isActive && s.catchUp.dueCount > 0;
    // "Keep going" pulls a bonus batch (cards due in the next 24h + unseen new
    // cards). It goes once a fetch came back empty, and needs a connection —
    // the just-made ratings must sync first.
    final canKeepGoing =
        !controller.finishedCatchUp &&
        !s.aheadExhausted &&
        !s.offline &&
        !noCards;
    return (
      turn: 'end',
      page: _Statement(
        key: ValueKey(paused ? 'study_catch_up_paused' : 'study_done'),
        title: noCards
            ? 'No cards yet.'
            : paused
            ? 'Enough for today.'
            : 'Done for today.',
        day: noCards ? null : StudyDay.start(controller.clock()),
        children: [
          if (widget.api != null && widget.store != null)
            RemediationSection(
              api: widget.api!,
              store: widget.store!,
              revision: controller.remediationRevision,
            ),
        ],
      ),
      pad: paused
          ? _key('Keep going', () => controller.continueCatchUp(s.catchUp))
          : canKeepGoing
          ? _key('Keep going', controller.keepGoing)
          : _key('Refresh', controller.refresh),
    );
  }
}

/// What the study place shows now: a page, what turns it, and its main button.
typedef _Page = ({Object turn, Widget page, StudyPad? pad});

/// The page over its main button. On a spread the button belongs to the right
/// page, and the fold runs on beside it.
class _Spread extends StatelessWidget {
  const _Spread({
    required this.spread,
    required this.fold,
    required this.page,
    required this.foot,
  });

  final bool spread;
  final bool fold;
  final Widget page;
  final List<Widget> foot;

  @override
  Widget build(BuildContext context) {
    final foot = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: this.foot,
    );
    if (!spread) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        // Drawn from the foot up, so a page turning over passes above the key.
        verticalDirection: VerticalDirection.up,
        children: [
          foot,
          Expanded(child: page),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (fold) const Center(child: FoldLine()),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          verticalDirection: VerticalDirection.up,
          children: [
            FractionallySizedBox(
              alignment: Alignment.centerRight,
              widthFactor: .5,
              child: foot,
            ),
            Expanded(child: page),
          ],
        ),
      ],
    );
  }
}

/// One card, set as a page or as two facing pages.
class _CardPage extends StatelessWidget {
  const _CardPage({
    super.key,
    required this.card,
    required this.showBack,
    required this.spread,
    this.folded = false,
    this.waitingScroll,
    this.beside,
    this.readingAction,
  });

  final ReviewCard card;
  final bool showBack;
  final bool spread;

  /// Whether he marked it as wrong.
  final bool folded;
  final ScrollController? waitingScroll;
  bool get waiting => waitingScroll != null;
  final Widget? beside;
  final Widget? readingAction;

  @override
  Widget build(BuildContext context) {
    final page = DogEar(folded: folded, child: _page(context));
    final primary = PrimaryScrollController.maybeOf(context);
    if (primary == null) return page;
    // An offstage scroll view must never attach to the live page's
    // controller. Keep the same tree when the question comes into view.
    return PrimaryScrollController(
      controller: waitingScroll ?? primary,
      child: page,
    );
  }

  Widget _page(BuildContext context) {
    final palette = context.palette;
    final margin = BookLayout.margin(context);
    final sink = BookLayout.sink(context);
    if (!spread) {
      return BookEdges(
        foot: true,
        child: SingleChildScrollView(
          key: ValueKey('study_content_${card.id}'),
          padding: EdgeInsets.fromLTRB(margin, sink, margin, 40),
          child: KeepsPlace(
            children: [
              CardQuestion(card: card, revealed: showBack),
              if (!waiting)
                _Reveal(
                  shown: showBack,
                  prepare: !_imageTag.hasMatch(card.back),
                  before: margin,
                  after: margin,
                  builder: (context) =>
                      CardAnswer(card: card, readingAction: readingAction),
                ),
            ],
          ),
        ),
      );
    }
    final gutter = BookLayout.gutter(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: BookEdges(
            foot: true,
            child: SingleChildScrollView(
              key: ValueKey('study_content_${card.id}'),
              padding: EdgeInsets.fromLTRB(margin, sink, gutter, 40),
              child: CardQuestion(card: card, revealed: showBack),
            ),
          ),
        ),
        ColoredBox(color: palette.rule, child: const SizedBox(width: 1)),
        Expanded(
          child: BookEdges(
            foot: true,
            child: PageTurn(
              pageKey: beside == null ? 'answer' : 'explainer',
              turning: beside == null ? Turning.lift : Turning.lay,
              child:
                  beside ??
                  SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(gutter, sink, margin, 40),
                    child: waiting
                        ? const SizedBox.shrink()
                        : _Reveal(
                            shown: showBack,
                            prepare: !_imageTag.hasMatch(card.back),
                            sideways: true,
                            before: gutter,
                            after: margin,
                            builder: (context) => CardAnswer(
                              card: card,
                              readingAction: readingAction,
                            ),
                          ),
                  ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The answer was folded away behind the page. On one page it swings down from
/// a crease under the question, on two it opens out from the fold. The question
/// never moves, unless the answer would land out of sight.
class _Reveal extends StatefulWidget {
  const _Reveal({
    required this.shown,
    required this.prepare,
    required this.builder,
    required this.before,
    required this.after,
    this.sideways = false,
  });

  final bool shown;
  final bool prepare;
  final bool sideways;

  /// The page's margins on either side of the answer.
  final double before;
  final double after;
  final WidgetBuilder builder;

  @override
  State<_Reveal> createState() => _RevealState();
}

class _RevealState extends State<_Reveal> with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    value: widget.shown ? 1 : 0,
  );

  /// Whether the answer is already set, out of sight, so showing it only has to
  /// unfold it. It waits until the page has turned and lies still.
  late bool _set = widget.shown;
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    if (!_set && widget.prepare) {
      _wait = Timer(PageTurn.duration + const Duration(milliseconds: 160), () {
        setState(() => _set = true);
      });
    }
  }

  @override
  void didUpdateWidget(_Reveal old) {
    super.didUpdateWidget(old);
    if (old.shown == widget.shown) return;
    _wait?.cancel();
    _set = true;
    if (!widget.shown || HouseMotion.isDisabled(context)) {
      _motion.value = widget.shown ? 1 : 0;
    } else {
      _motion.forward(from: 0);
    }
    if (widget.shown) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _bringIntoView());
    }
  }

  /// After a question that fills the page, scroll just far enough to read.
  void _bringIntoView() {
    if (!mounted) return;
    final scrollable = Scrollable.maybeOf(context);
    final box = context.findRenderObject();
    if (scrollable == null || box is! RenderBox) return;
    final position = scrollable.position;
    final view = scrollable.context.findRenderObject()! as RenderBox;
    final top = box.localToGlobal(Offset.zero, ancestor: view).dy;
    final height = position.viewportDimension;
    final overflow = top + box.size.height - height;
    if (overflow <= 0 || top < height * .45) return;
    final by = overflow < top - height * .2 ? overflow : top - height * .2;
    final target = (position.pixels + by).clamp(0.0, position.maxScrollExtent);
    if (HouseMotion.isDisabled(context)) return position.jumpTo(target);
    unawaited(
      position.animateTo(
        target,
        duration: HouseMotion.slow,
        curve: HouseMotion.standard,
      ),
    );
  }

  @override
  void dispose() {
    _wait?.cancel();
    _motion.dispose();
    super.dispose();
  }

  /// Lets go at once and lands softly.
  static const _fall = Cubic(.2, .55, .2, 1);

  @override
  Widget build(BuildContext context) {
    if (!_set || !widget.shown && !widget.prepare) {
      return const SizedBox.shrink();
    }
    return Offstage(
      offstage: !widget.shown,
      child: ExcludeFocus(excluding: !widget.shown, child: _answer(context)),
    );
  }

  Widget _answer(BuildContext context) {
    final palette = context.palette;
    return AnimatedBuilder(
      animation: _motion,
      child: widget.builder(context),
      builder: (context, child) {
        final t = _fall.transform(_motion.value);
        final answer = Unfold(
          open: t,
          sideways: widget.sideways,
          before: widget.before,
          after: widget.after,
          child: Padding(
            padding: EdgeInsets.only(top: widget.sideways ? 0 : 27),
            child: child,
          ),
        );
        if (widget.sideways) return answer;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 27),
            // The crease, which stays as the rule between the two.
            ColoredBox(color: palette.rule, child: const SizedBox(height: 1)),
            answer,
          ],
        );
      },
    );
  }
}

/// One line, just above the main button, that leaves by itself.
class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        BookLayout.isSpread(context)
            ? BookLayout.gutter(context)
            : BookLayout.margin(context),
        8,
        BookLayout.margin(context),
        0,
      ),
      child: Text(text, style: RecallType.say(context.palette.soft)),
    ),
  );
}

/// A page that says one thing: the end of a session, or a problem.
class _Statement extends StatelessWidget {
  const _Statement({
    super.key,
    required this.title,
    this.children = const [],
    this.day,
  });

  final String title;
  final List<Widget> children;

  /// The day whose drawing closes the page.
  final DateTime? day;

  @override
  Widget build(BuildContext context) {
    final margin = BookLayout.margin(context);
    final sink = BookLayout.sink(context);
    final statement = BookStatement(title);
    final height = MediaQuery.sizeOf(context).height;
    // It takes the room that is left and goes when there is none.
    Widget? drawing(double width) => day == null || BookLayout.isLow(context)
        ? null
        : SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Tailpiece(
                day: day!,
                size: (width * .86).clamp(
                  120.0,
                  // Turned on its side an unfolded phone has less height.
                  height * (BookLayout.isRoomy(context) ? .35 : .4),
                ),
              ),
            ),
          );
    return LayoutBuilder(
      builder: (context, room) {
        if (!BookLayout.isSpread(context)) {
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, sink, margin, 0),
                sliver: SliverList.list(
                  children: [
                    statement,
                    const SizedBox(height: 32),
                    ...children,
                  ],
                ),
              ),
              ?drawing(room.maxWidth - 2 * BookLayout.edge(context)),
            ],
          );
        }
        final gutter = BookLayout.gutter(context);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(margin, sink, gutter, 40),
                child: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: statement,
                ),
              ),
            ),
            Expanded(
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gutter, sink + 8, margin, 0),
                    sliver: SliverList.list(children: children),
                  ),
                  ?drawing(room.maxWidth / 2 - gutter - margin),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The page before the first card. Cards kept on the device arrive before
/// anyone could read a message, so the line only appears when they don't.
class _Opening extends StatefulWidget {
  const _Opening({super.key});

  @override
  State<_Opening> createState() => _OpeningState();
}

class _OpeningState extends State<_Opening> {
  bool _slow = false;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 700), () {
      setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_slow
      ? const SizedBox.expand()
      : Padding(
          padding: EdgeInsets.fromLTRB(
            BookLayout.margin(context),
            BookLayout.sink(context),
            BookLayout.margin(context),
            0,
          ),
          child: Semantics(
            liveRegion: true,
            child: Text(
              'Getting your cards.',
              style: RecallType.say(context.palette.soft),
            ),
          ),
        );
}

/// The flag reasons, in display order. The value maps to the note_flags CHECK
/// constraint; the label is the sheet's tap target.
const List<SheetItem> _flagReasons = [
  (value: 'wrong', label: 'The answer is wrong'),
  (value: 'confusing', label: 'It’s confusing'),
  (value: 'too_long', label: 'It’s too long'),
  (value: 'duplicate', label: 'It’s a duplicate'),
  (value: 'delete', label: 'Delete it'),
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
