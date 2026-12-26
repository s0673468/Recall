import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/widgets/book/arriving.dart';
import '../../../../core/widgets/book/book_edges.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../core/widgets/frame/app_head.dart';
import '../../../../core/widgets/frame/main_button.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/page_feedback_service.dart';
import '../../domain/figure_box.dart';
import '../../domain/primer_layout.dart';
import '../../domain/stats_models.dart';
import '../widgets/card_face.dart';
import '../widgets/figure_ink.dart';
import '../widgets/try_it.dart';

/// An explainer to go on with.
typedef NextPage = ({String title, void Function(BuildContext context) open});

/// One explainer, on its own page. Its title moves up beside the arrow once
/// the large one has scrolled away. Opened from a card, the way back to it
/// waits at the end, where the main button always is.
class PrimerScreen extends StatefulWidget {
  final ConceptPage page;
  final List<ConceptNodeInfo> conceptNodes;

  /// Opened from an answer, so the way back leads to that card.
  final bool fromCard;

  /// Ends with a card or two he keeps missing here. Off behind an answer, where
  /// the way back to that card is all he needs.
  final bool tryIt;

  /// The one after it in the contents, for reading on.
  final NextPage? next;

  const PrimerScreen({
    super.key,
    required this.page,
    required this.conceptNodes,
    this.fromCard = false,
    this.tryIt = false,
    this.next,
  });

  @override
  State<PrimerScreen> createState() => _PrimerScreenState();
}

class _PrimerScreenState extends State<PrimerScreen> {
  bool _titled = false;
  bool _ended = false;

  bool _follow(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    final titled = metrics.pixels > 56;
    final ended = metrics.extentAfter < 80;
    if (titled != _titled || ended != _ended) {
      // A first layout reports its size while the frame is still being built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _titled = titled;
          _ended = ended;
        });
      });
      WidgetsBinding.instance.scheduleFrame();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final foot = widget.fromCard
        ? 12 + MainAction.height + MainAction.below(context, bar: false)
        : 0.0;
    return BookLeaf(
      title: widget.page.title,
      titled: _titled,
      child: Stack(
        fit: StackFit.expand,
        children: [
          NotificationListener<ScrollMetricsNotification>(
            onNotification: (n) => n.depth == 0 && _follow(n.metrics),
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: (n) => n.depth == 0 && _follow(n.metrics),
              child: BookEdges(
                child: PrimerContent(
                  page: widget.page,
                  conceptNodes: widget.conceptNodes,
                  foot: foot,
                  tryIt: widget.tryIt,
                  next: widget.next,
                ),
              ),
            ),
          ),
          if (widget.fromCard)
            Align(
              alignment: Alignment.bottomCenter,
              child: IgnorePointer(
                ignoring: !_ended,
                child: ExcludeSemantics(
                  excluding: !_ended,
                  child: AnimatedOpacity(
                    opacity: _ended ? 1 : 0,
                    duration: HouseMotion.duration(context, HouseMotion.base),
                    curve: HouseMotion.standard,
                    child: MainButton(
                      buttonKey: const Key('recall_primer_back'),
                      label: 'Back to the card',
                      onPressed: () => Navigator.maybePop(context),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The explainer itself, rendered through the same HTML/LaTeX pipeline as a
/// study card. Shared by the full page and the page facing a card.
class PrimerContent extends StatelessWidget {
  final ConceptPage page;
  final List<ConceptNodeInfo> conceptNodes;
  final ScrollController? controller;

  /// Lies beside the open card, under its running head.
  final bool facing;
  final VoidCallback? onClose;

  /// Height kept free at the end for a key that floats over the page.
  final double foot;
  final bool tryIt;
  final NextPage? next;

  const PrimerContent({
    super.key,
    required this.page,
    required this.conceptNodes,
    this.controller,
    this.facing = false,
    this.onClose,
    this.foot = 0,
    this.tryIt = false,
    this.next,
  });

  // Parser caches validate the body text as well as this stable identity, so
  // an in-session refresh can never reuse an older primer revision.
  /// One text block, drawn paragraph by paragraph so the blank line between
  /// paragraphs shows as a gap (the card renderer folds it into one line
  /// break). Display only: the page text is unchanged.
  Widget _body(String html, String cacheKey, TextStyle style) {
    final paragraphs = [
      for (final paragraph in splitTopLevelParagraphs(html))
        if (paragraph.trim() case final text when text.isNotEmpty) text,
    ];
    Widget face(String text, String key) => CardFace(
      html: text,
      hasLatex: true,
      revealCloze: true,
      selectable: false,
      textAlign: TextAlign.start,
      prose: true,
      cacheKey: key,
      style: style,
    );
    if (paragraphs.length < 2) {
      return face(paragraphs.firstOrNull ?? html, cacheKey);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, paragraph) in paragraphs.indexed) ...[
          if (index > 0) SizedBox(height: style.fontSize! * .8),
          face(paragraph, '$cacheKey:p$index'),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final blocks = layoutPrimerBody(
      page.bodyHtml,
      page.extraFigures,
      sections: true,
    );
    final sectioned = blocks.any(
      (block) => block is PrimerTextBlock && block.heading != null,
    );
    final margin = BookLayout.margin(context);
    final sink = facing ? BookLayout.sink(context) : 8.0;
    final feedback = context
        .dependOnInheritedWidgetOfExactType<PrimerFeedbackScope>();
    var text = 0;
    TextStyle read(TextStyle style) => BookLayout.reading(context, style);
    final children = <Widget>[
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Semantics(header: true, child: PrimerTitle(page.title)),
          ),
          if (onClose != null)
            Transform.translate(
              offset: const Offset(10, -4),
              child: HeadAction(
                key: const Key('recall_primer_close'),
                label: 'Close',
                onPressed: onClose,
              ),
            ),
        ],
      ),
      const SizedBox(height: 20),
      if (page.figureSvg case final svg?)
        _Picture(
          space: const EdgeInsets.only(bottom: 24),
          child: _PrimerFigure(
            svg: svg,
            title: page.title,
            figureKey: ValueKey('recall_primer_figure_${page.nodeId}'),
          ),
        ),
      for (final block in blocks)
        if (block is PrimerFigureBlock)
          _Picture(
            space: const EdgeInsets.symmetric(vertical: 28),
            child: _PrimerFigure(
              svg: block.figure.svg,
              title: page.title,
              figureKey: ValueKey(
                'recall_primer_extra_figure_${page.nodeId}_${block.index}',
              ),
            ),
          )
        else if (block is PrimerTextBlock) ...[
          // The opening line is set larger, which says "in short" by itself.
          if (block.heading case final heading?
              when !(text == 0 && heading == 'In short'))
            Padding(
              padding: EdgeInsets.only(top: text == 0 ? 0 : 36, bottom: 10),
              child: Semantics(
                header: true,
                child: Text(heading, style: read(RecallType.heading(palette))),
              ),
            ),
          _body(
            block.html,
            page.extraFigures.isEmpty && !sectioned
                ? 'primer:${page.nodeId}'
                : 'primer:${page.nodeId}:$text',
            text++ == 0 && block.heading == 'In short'
                ? read(RecallType.lede(palette))
                : read(RecallType.body(palette)),
          ),
        ],
      if (tryIt)
        if (PracticeScope.maybeOf(context) case final practice?)
          TryIt(
            key: ValueKey(('recall_try_it', page.nodeId)),
            practice: practice,
            nodeId: page.nodeId,
          ),
      // Feedback follows the last paragraph, where reading ends.
      if (feedback != null) ...[
        const SizedBox(height: 40),
        _PageFeedback(
          key: ValueKey((feedback.service, page.nodeId)),
          service: feedback.service,
          node: page.nodeId,
        ),
      ],
      if (next case final next?) ...[
        const SizedBox(height: 40),
        BookEntry(
          key: const Key('recall_primer_next'),
          title: next.title,
          semanticsLabel: 'Next: ${next.title}',
          above: 'Next',
          book: true,
          line: false,
          onTap: () => next.open(context),
        ),
      ],
    ];
    final view = MediaQuery.viewPaddingOf(context);
    final pad = facing
        ? EdgeInsets.fromLTRB(BookLayout.gutter(context), sink, margin, 40)
        : EdgeInsets.fromLTRB(
            0,
            sink,
            0,
            (foot == 0 ? view.bottom : foot) + 40,
          );
    return ColoredBox(
      color: palette.page,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The text keeps a book's measure and pictures may be wider; the
          // whole width still scrolls.
          final side = facing
              ? 0.0
              : !BookLayout.isSpread(context)
              ? BookLayout.edge(context)
              : ((constraints.maxWidth - 620) / 2).clamp(
                  margin < 48 ? margin : 48.0,
                  double.infinity,
                );
          return SingleChildScrollView(
            key: PageStorageKey('recall_primer_scroll_${page.nodeId}'),
            controller: controller,
            padding: pad + EdgeInsets.symmetric(horizontal: side),
            child: KeyedSubtree(
              key: const Key('recall_primer_hero'),
              child: Arriving(
                children: [
                  for (final child in children)
                    child is _Picture ? child : BookMeasure(child: child),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// How an explainer begins: its picture, its title and its first line.
class PrimerOpening extends StatelessWidget {
  const PrimerOpening({super.key, required this.page});

  final ConceptPage page;

  /// Longer than this it is no opening line but the text itself.
  static const _short = 260;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final blocks = layoutPrimerBody(
      page.bodyHtml,
      page.extraFigures,
      sections: true,
    );
    final first = blocks.whereType<PrimerTextBlock>().firstOrNull;
    final figure =
        page.figureSvg ??
        blocks.whereType<PrimerFigureBlock>().firstOrNull?.figure.svg;
    final drawing = figure == null ? null : tightFigure(figure);
    final line = first == null
        ? ''
        : splitTopLevelParagraphs(first.html).first.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (drawing != null) ...[
          _Fitted(
            drawing: drawing,
            child: SvgPicture.string(
              drawing,
              colorMapper: const FigureInk(),
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
          const SizedBox(height: 24),
        ],
        BookMeasure(child: PrimerTitle(page.title)),
        if (line.isNotEmpty && line.length <= _short) ...[
          const SizedBox(height: 12),
          BookMeasure(
            child: CardFace(
              html: line,
              hasLatex: true,
              revealCloze: true,
              selectable: false,
              textAlign: TextAlign.start,
              style: BookLayout.reading(context, RecallType.note(palette)),
            ),
          ),
        ],
      ],
    );
  }
}

/// An explainer's name. With large text a long word is set smaller rather than
/// broken in two.
class PrimerTitle extends StatelessWidget {
  const PrimerTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) {
      final style = BookLayout.reading(
        context,
        RecallType.title(context.palette),
      );
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final longest = painter.minIntrinsicWidth;
      painter.dispose();
      final fit = longest > room.maxWidth ? room.maxWidth / longest * .98 : 1.0;
      return Text(text, style: style.copyWith(fontSize: style.fontSize! * fit));
    },
  );
}

final _viewBox = RegExp(
  r'viewBox\s*=\s*"\s*[-\d.]+[\s,]+[-\d.]+[\s,]+([\d.]+)[\s,]+([\d.]+)',
);

/// The figure's own shape, or the usual canvas when it does not say. Bounded,
/// because an unbounded SvgPicture asserts in layout.
double _figureRatio(String svg) {
  final box = _viewBox.firstMatch(svg);
  final width = double.tryParse(box?.group(1) ?? '') ?? 0;
  final height = double.tryParse(box?.group(2) ?? '') ?? 0;
  if (width <= 0 || height <= 0) return 600 / 360;
  return (width / height).clamp(.6, 4.0);
}

/// A picture on its own line, as wide as the page allows.
class _Picture extends StatelessWidget {
  const _Picture({required this.space, required this.child});

  final EdgeInsets space;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(padding: space, child: child);
}

/// A drawing in its own shape. On a wide page it stops growing before it
/// pushes the words off the screen.
class _Fitted extends StatelessWidget {
  const _Fitted({required this.drawing, required this.child});

  final String drawing;
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: BookLayout.pictureHeight(context)),
      child: AspectRatio(aspectRatio: _figureRatio(drawing), child: child),
    ),
  );
}

/// A figure drawn straight on the page. Tapping it opens it large with
/// pinch-zoom; Back closes it. Markup that fails to parse renders nothing
/// instead of breaking the page.
class _PrimerFigure extends StatefulWidget {
  final String svg;
  final String title;
  final Key figureKey;

  const _PrimerFigure({
    required this.svg,
    required this.title,
    required this.figureKey,
  });

  @override
  State<_PrimerFigure> createState() => _PrimerFigureState();
}

class _PrimerFigureState extends State<_PrimerFigure> {
  late String _drawing = tightFigure(widget.svg);

  @override
  void didUpdateWidget(_PrimerFigure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.svg != widget.svg) _drawing = tightFigure(widget.svg);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Open figure large',
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              FigureZoomScreen(svg: widget.svg, title: widget.title),
        ),
      ),
      child: _Fitted(
        drawing: _drawing,
        child: SvgPicture.string(
          _drawing,
          key: widget.figureKey,
          fit: BoxFit.contain,
          colorMapper: const FigureInk(),
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    ),
  );
}

/// One figure on its own screen, fitted to it; pinch zooms and drags pan.
class FigureZoomScreen extends StatelessWidget {
  final String svg;

  /// The explainer it belongs to.
  final String title;

  const FigureZoomScreen({super.key, required this.svg, this.title = ''});

  @override
  Widget build(BuildContext context) => BookLeaf(
    title: title,
    child: InteractiveViewer(
      key: const Key('recall_figure_zoom'),
      maxScale: 5,
      child: SizedBox.expand(
        child: SvgPicture.string(
          svg,
          fit: BoxFit.contain,
          colorMapper: const FigureInk(),
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    ),
  );
}

class PrimerFeedbackScope extends InheritedWidget {
  final PageFeedbackService service;
  const PrimerFeedbackScope({
    super.key,
    required this.service,
    required super.child,
  });
  @override
  bool updateShouldNotify(PrimerFeedbackScope oldWidget) =>
      service != oldWidget.service;
}

class _PageFeedback extends StatefulWidget {
  final PageFeedbackService service;
  final String node;
  const _PageFeedback({super.key, required this.service, required this.node});
  @override
  State<_PageFeedback> createState() => _PageFeedbackState();
}

class _PageFeedbackState extends State<_PageFeedback> {
  static const reasons = {
    'confusing': 'Confusing',
    'wrong': 'Wrong',
    'too_long': 'Too long',
  };
  bool choosing = false;

  @override
  void initState() {
    super.initState();
    widget.service.open(widget.node);
  }

  @override
  void dispose() {
    widget.service.close(widget.node);
    super.dispose();
  }

  void choose(String value) {
    setState(() => choosing = false);
    widget.service.choose(widget.node, value);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) => _controls(context),
  );

  Widget _controls(BuildContext context) {
    final reason = widget.service.reason(widget.node);
    final enabled = widget.service.enabled(widget.node);
    final flag = reasons[reason];
    Widget word(String label, bool selected, VoidCallback tap) =>
        HouseChoiceChip(
          label: label,
          selected: selected,
          onTap: enabled ? tap : null,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: context.palette.rule,
          child: const SizedBox(height: 1),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          children: [
            word('Helpful', reason == 'helpful', () => choose('helpful')),
            word(flag ?? 'Flag', flag != null || choosing, () {
              if (flag != null) {
                choose(reason!);
              } else {
                setState(() => choosing = !choosing);
              }
            }),
          ],
        ),
        if (choosing && enabled)
          Wrap(
            spacing: 8,
            children: [
              for (final item in reasons.entries)
                word(item.value, false, () => choose(item.key)),
            ],
          ),
      ],
    );
  }
}
