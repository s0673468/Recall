import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_sheet.dart';
import '../../../../core/widgets/book/foot_key.dart';
import '../../../../core/widgets/book/page_edges.dart';
import '../../../../core/widgets/book/page_turn.dart';
import '../../../../core/widgets/book/running_head.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_theme.dart';
import '../../../../theme/recall_type.dart';
import '../../application/review_controller.dart';
import '../../application/review_state.dart';
import '../../data/local_review_preferences.dart';
import '../../data/local_review_store.dart';
import '../../data/models.dart';
import '../../data/recall_api.dart';
import '../../domain/card_back.dart';
import '../../domain/concept_attribution.dart';
import '../../domain/stats_models.dart';
import '../widgets/card_face.dart';
import '../widgets/remediation_rows.dart';
import '../widgets/study_pad.dart';
import '../widgets/study_reading_action.dart';
import 'primer_screen.dart';

/// The open page: a question, its answer, and one row of keys. A session is a
/// run of pages that ends on the coloured sheet at the back of the book.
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

class _StudyScreenState extends State<StudyScreen> {
  final _reading = GlobalKey<StudyReadingActionState>();
  final _explainerScroll = ScrollController();

  /// The page beside the card on a spread, and the card it was opened from.
  ({int cardId, ConceptPage page, List<ConceptNodeInfo> nodes})? _beside;

  /// Whether the page now leaving goes back into the pages still to come.
  bool _putBack = false;

  ReviewController get controller => widget.controller;
  bool get _nativeIos => widget.nativeIos ?? recallRunsAsNativeIos();
  bool get _undoable => controller.canUndo && !controller.undoInFlight;

  @override
  void dispose() {
    _explainerScroll.dispose();
    super.dispose();
  }

  void _undo() {
    if (!_undoable) return;
    _putBack = true;
    unawaited(controller.undo());
  }

  void _rate(ReviewCard card, Map<Rating, Duration> intervals, Rating rating) {
    if (!controller.state.showBack) return;
    _putBack = rating == Rating.again;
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
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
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
    final state = controller.state;
    if (onRate == null) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.space) {
      // A focused button owns Space for activation. Only the study surface
      // consumes the review shortcut, preventing the default scroll action.
      if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
      if (reading) {
        _scrollBeside();
      } else if (state.showBack) {
        onRate(Rating.good);
      } else {
        controller.flip();
      }
    } else if (_ratings[key] case final rating?) {
      onRate(rating);
    } else if (key == LogicalKeyboardKey.keyR && state.showBack) {
      _reading.currentState?.openFirst();
    } else if (key == LogicalKeyboardKey.escape && reading) {
      _closeBeside();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _showMenu() async {
    final state = controller.state;
    final cardId = state.current?.id;
    final plan = state.catchUp;
    String? deck;
    for (final row in state.decks) {
      if (row.deckId == state.deckFilter) deck = row.name.split('::').last;
    }
    final choice = await showBookSheet(
      context,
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
        _putBack = false;
        await _absorbRefusedSave(controller.hideCurrent('dislike'));
      case 'flag' when sameCard:
        await _showFlagSheet(cardId);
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
  Future<void> _showFlagSheet(int cardId) async {
    final reason = await showBookSheet(
      context,
      title: 'What’s wrong with this card?',
      groups: const [_flagReasons],
    );
    if (!mounted || reason == null) return;
    if (controller.state.current?.id != cardId) return;
    _putBack = false;
    await _absorbRefusedSave(
      reason == 'delete'
          ? controller.hideCurrent(reason)
          : controller.flag(reason),
    );
  }

  Widget _head({bool onEndpaper = false}) {
    final color = onEndpaper ? context.palette.onEndpaper : null;
    return RunningHead(
      onEndpaper: onEndpaper,
      actions: [
        if (_undoable)
          HeadAction(
            key: const Key('recall_study_undo'),
            label: 'Undo',
            color: color,
            onPressed: _undo,
          ),
        HeadMenuButton(color: color, onPressed: _showMenu),
      ],
    );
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

      final (String place, Widget page) = s.loading
          ? (
              'loading',
              _Opening(key: const ValueKey('study_loading'), head: _head()),
            )
          : s.error != null && s.queue.isEmpty
          ? ('error', _error(s.error!))
          : card == null
          ? ('end', _endpaper(s))
          : ('session', _session(s, card, spread: spread, onRate: rate));

      return Focus(
        autofocus: true,
        onKeyEvent: (node, event) => _onKey(
          node,
          event,
          reading: reading,
          onRate: card == null ? null : rate,
        ),
        child: Builder(
          builder: (focusContext) => Listener(
            behavior: HitTestBehavior.opaque,
            // A click back into Study restores its shortcuts without
            // revealing. Web text fields unfocus on pointer-down outside their
            // input, so take focus afterward.
            onPointerUp: (_) => Focus.of(focusContext).requestFocus(),
            child: PageTurn(
              pageKey: place,
              putBack: _putBack && place == 'session',
              child: page,
            ),
          ),
        ),
      );
    },
  );

  Widget _session(
    ReviewState s,
    ReviewCard card, {
    required bool spread,
    required ValueChanged<Rating> onRate,
  }) {
    final palette = context.palette;
    final linked =
        s.showBack &&
        widget.api != null &&
        ConceptAttribution.readingPageIds(card.tags).isNotEmpty;
    final page = _CardPage(
      key: ValueKey('study_card_${card.id}'),
      card: card,
      showBack: s.showBack,
      spread: spread,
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
              key: _reading,
              store: widget.store,
              api: widget.api!,
              tags: card.tags,
              nativeIos: _nativeIos,
              onOpen: !spread
                  ? null
                  : (page, nodes) => setState(
                      () =>
                          _beside = (cardId: card.id, page: page, nodes: nodes),
                    ),
            ),
    );
    final notice =
        controller.flagNotice ??
        (s.syncErrors > 0 ? 'Some reviews couldn’t sync' : null);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: recallSystemBars(palette.page),
      child: Column(
        children: [
          SafeArea(left: false, right: false, bottom: false, child: _head()),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                PageTurn(
                  pageKey: (card.id, s.reviewedThisSession),
                  putBack: _putBack,
                  child: page,
                ),
                IgnorePointer(
                  child: PageEdges(
                    done: s.reviewedThisSession,
                    left: s.remaining,
                  ),
                ),
                if (notice != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _Notice(notice),
                  ),
              ],
            ),
          ),
          StudyPad(
            revealed: s.showBack,
            enabled: !controller.rateInFlight,
            onReveal: controller.flip,
            onRate: onRate,
          ),
        ],
      ),
    );
  }

  Widget _error(String message) => _Statement(
    key: const ValueKey('study_error'),
    head: _head(),
    title: 'Couldn’t load your cards.',
    foot: FootKey(
      label: 'Try again',
      primary: true,
      onPressed: controller.refresh,
    ),
    children: [Text(message, style: RecallType.note(context.palette))],
  );

  Widget _endpaper(ReviewState s) {
    final palette = context.palette;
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
    final notice = controller.flagNotice;
    return _Statement(
      key: ValueKey(paused ? 'study_catch_up_paused' : 'study_done'),
      endpaper: !noCards,
      head: _head(onEndpaper: !noCards),
      title: noCards
          ? 'No cards yet.'
          : paused
          ? 'Enough for today.'
          : 'Done for today.',
      foot: FootKey(
        label: paused || canKeepGoing ? 'Keep going' : 'Refresh',
        color: noCards ? null : palette.endpaperKey,
        onColor: noCards ? null : palette.onEndpaper,
        onPressed: paused
            ? () => controller.continueCatchUp(s.catchUp)
            : canKeepGoing
            ? controller.keepGoing
            : controller.refresh,
      ),
      children: [
        if (notice != null)
          Semantics(
            liveRegion: true,
            child: Text(
              notice,
              style: RecallType.ui(palette.onEndpaper, size: 17),
            ),
          ),
        if (widget.api != null && widget.store != null)
          RemediationSection(
            api: widget.api!,
            store: widget.store!,
            revision: controller.remediationRevision,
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
    this.beside,
    this.readingAction,
  });

  final ReviewCard card;
  final bool showBack;
  final bool spread;
  final Widget? beside;
  final Widget? readingAction;

  static final _markup = RegExp(r'<[^>]+>|\{\{c\d+::|\}\}');
  static final _maths = RegExp(
    r'\\\(.+?\\\)|\\\[.+?\\\]|\$\$.+?\$\$',
    dotAll: true,
  );

  /// Roughly how many letters [html] takes on the page.
  static int _letters(String html) =>
      html.replaceAll(_maths, 'xxxxxxxx').replaceAll(_markup, '').trim().length;

  static bool _large(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(16) > 21;

  static bool _wide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 1100;

  Widget _question(BuildContext context, RecallPalette palette) => CardFace(
    html: card.front,
    previousCardFields: const [],
    textAlign: TextAlign.start,
    hasLatex: card.hasLatex,
    latexSvg: card.latexSvg,
    cacheKey: '${card.id}:front',
    style: RecallType.question(
      palette,
      _letters(card.front),
      large: _large(context),
      wide: _wide(context),
    ),
    selectable: false,
    balanced: true,
    // The deleted answers live in the front's {{cN::…}} markup, so the front
    // itself fills them in on flip (the back is the extra field and is often
    // just a summary). A no-op for non-cloze fronts.
    revealCloze: showBack,
  );

  Widget _answer(BuildContext context, RecallPalette palette) {
    final parts = splitCardBack(card.back);
    Widget face(
      String html,
      String suffix,
      TextStyle style, {
      bool svg = false,
      String? priorAnswer,
    }) => CardFace(
      previousCardFields: [card.front, ?priorAnswer],
      html: html,
      hasLatex: card.hasLatex,
      latexSvg: svg ? card.latexSvg : null,
      cacheKey: '${card.id}:back$suffix',
      selectable: false,
      textAlign: TextAlign.start,
      style: style,
      revealCloze: true,
    );
    return Column(
      key: ValueKey('study_answer_${card.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (parts == null)
          face(card.back, '', RecallType.plainAnswer(palette), svg: true)
        else ...[
          face(
            parts.answer,
            ':answer',
            parts.answer.replaceAll(_maths, '').trim().isEmpty
                ? RecallType.formula(palette)
                : RecallType.answer(
                    palette,
                    _letters(parts.answer),
                    large: _large(context),
                    wide: _wide(context),
                  ),
          ),
          const SizedBox(height: 16),
          face(
            parts.anchor,
            ':anchor',
            RecallType.note(palette, wide: _wide(context)),
            priorAnswer: parts.answer,
          ),
        ],
        ?readingAction,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final margin = BookLayout.margin(context);
    final sink = BookLayout.sink(context);
    if (!spread) {
      return SingleChildScrollView(
        key: ValueKey('study_content_${card.id}'),
        padding: EdgeInsets.fromLTRB(margin, sink, margin, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _question(context, palette),
            _Reveal(
              shown: showBack,
              rule: true,
              builder: (context) => _answer(context, palette),
            ),
          ],
        ),
      );
    }
    final gutter = BookLayout.gutter(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            key: ValueKey('study_content_${card.id}'),
            padding: EdgeInsets.fromLTRB(margin, sink, gutter, 40),
            child: _question(context, palette),
          ),
        ),
        ColoredBox(color: palette.rule, child: const SizedBox(width: 1)),
        Expanded(
          child: PageTurn(
            pageKey: beside == null ? 'answer' : 'explainer',
            putBack: beside == null,
            child:
                beside ??
                SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(gutter, sink, margin, 40),
                  child: _Reveal(
                    shown: showBack,
                    rule: false,
                    builder: (context) => _answer(context, palette),
                  ),
                ),
          ),
        ),
      ],
    );
  }
}

/// The answer arrives under a rule that draws across the page. The question
/// above it never moves, unless the answer would land out of sight.
class _Reveal extends StatefulWidget {
  const _Reveal({
    required this.shown,
    required this.rule,
    required this.builder,
  });

  final bool shown;
  final bool rule;
  final WidgetBuilder builder;

  @override
  State<_Reveal> createState() => _RevealState();
}

class _RevealState extends State<_Reveal> with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: widget.shown ? 1 : 0,
  );

  @override
  void didUpdateWidget(_Reveal old) {
    super.didUpdateWidget(old);
    if (old.shown == widget.shown) return;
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
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.shown) return const SizedBox.shrink();
    final palette = context.palette;
    return AnimatedBuilder(
      animation: _motion,
      child: widget.builder(context),
      builder: (context, child) {
        final t = Curves.easeOutCubic.transform(_motion.value);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.rule)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 26),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  heightFactor: 1,
                  child: FractionallySizedBox(
                    widthFactor: t,
                    child: ColoredBox(
                      color: palette.ink,
                      child: const SizedBox(height: 1),
                    ),
                  ),
                ),
              ),
            Opacity(
              opacity: t,
              child: Transform.translate(
                offset: Offset(0, 10 * (1 - t)),
                child: child,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One line, just above the keys, that leaves by itself.
class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.page,
          border: Border(top: BorderSide(color: palette.rule)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: BookLayout.margin(context),
            vertical: 14,
          ),
          child: Text(text, style: RecallType.ui(palette.ink)),
        ),
      ),
    );
  }
}

/// A page that says one thing: the end of a session, or a problem.
class _Statement extends StatelessWidget {
  const _Statement({
    super.key,
    required this.head,
    required this.title,
    required this.foot,
    this.children = const [],
    this.endpaper = false,
  });

  final Widget head;
  final String title;
  final Widget foot;
  final List<Widget> children;
  final bool endpaper;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final ground = endpaper ? palette.endpaper : palette.page;
    final ink = endpaper ? palette.onEndpaper : palette.ink;
    final margin = BookLayout.margin(context);
    final gutter = BookLayout.gutter(context);
    final spread = BookLayout.isSpread(context);
    final sink = BookLayout.sink(context);
    final statement = Semantics(
      header: true,
      child: Text(title, style: RecallType.statement(ink)),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: recallSystemBars(ground),
      child: ColoredBox(
        color: ground,
        child: Column(
          children: [
            SafeArea(left: false, right: false, bottom: false, child: head),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Every page is behind him now.
                  if (endpaper)
                    PageEdges(
                      done: PageEdges.sheets,
                      left: 0,
                      color: palette.onEndpaper.withValues(alpha: .45),
                    ),
                  if (spread)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            padding: EdgeInsets.fromLTRB(
                              margin,
                              sink,
                              gutter,
                              40,
                            ),
                            child: Align(
                              alignment: AlignmentDirectional.topStart,
                              child: statement,
                            ),
                          ),
                        ),
                        Expanded(
                          child: ListView(
                            padding: EdgeInsets.fromLTRB(
                              gutter,
                              sink + 10,
                              margin,
                              40,
                            ),
                            children: children,
                          ),
                        ),
                      ],
                    )
                  else
                    ListView(
                      padding: EdgeInsets.fromLTRB(margin, sink, margin, 40),
                      children: [
                        statement,
                        const SizedBox(height: 40),
                        ...children,
                      ],
                    ),
                ],
              ),
            ),
            SizedBox(width: double.infinity, child: foot),
          ],
        ),
      ),
    );
  }
}

/// The page before the first card. Cards kept on the device arrive before
/// anyone could read a message, so the line only appears when they don't.
class _Opening extends StatefulWidget {
  const _Opening({super.key, required this.head});
  final Widget head;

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
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: recallSystemBars(palette.page),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SafeArea(
            left: false,
            right: false,
            bottom: false,
            child: widget.head,
          ),
          if (_slow)
            Padding(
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
                  style: RecallType.question(
                    palette,
                    0,
                  ).copyWith(color: palette.soft),
                ),
              ),
            ),
        ],
      ),
    );
  }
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
