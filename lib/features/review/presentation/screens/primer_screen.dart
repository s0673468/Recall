import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:house_style/house_style.dart';

import '../../../../theme/ui_tokens.dart';
import '../../application/page_feedback_service.dart';
import '../../domain/primer_layout.dart';
import '../../domain/stats_models.dart';
import '../widgets/card_face.dart';

/// Read-only concept primer rendered through the same HTML/LaTeX pipeline as a
/// study card.
class PrimerScreen extends StatelessWidget {
  final ConceptPage page;
  final List<ConceptNodeInfo> conceptNodes;

  const PrimerScreen({
    super.key,
    required this.page,
    required this.conceptNodes,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: HsColors.canvas,
    appBar: AppBar(
      backgroundColor: HsColors.canvas,
      foregroundColor: HsColors.textPrimary,
      elevation: 0,
      title: const Text('Read'),
    ),
    body: PrimerContent(page: page, conceptNodes: conceptNodes),
  );
}

/// The same independently scrolling primer used by routes and the Study pane.
class PrimerContent extends StatelessWidget {
  final ConceptPage page;
  final List<ConceptNodeInfo> conceptNodes;

  const PrimerContent({
    super.key,
    required this.page,
    required this.conceptNodes,
  });

  String? get _module {
    for (final node in conceptNodes) {
      if (node.nodeId == page.nodeId) return node.module;
    }
    return null;
  }

  // Parser caches validate the body text as well as this stable identity, so
  // an in-session refresh can never reuse an older primer revision.
  /// One text block, drawn paragraph by paragraph so the blank line between
  /// paragraphs shows as a gap (the card renderer folds it into one line
  /// break). Display only: the page text is unchanged.
  Widget _body(String html, String cacheKey, TextStyle style) {
    final paragraphs = [
      for (final paragraph in splitTopLevelParagraphs(html))
        if (paragraph.trim().isNotEmpty) paragraph,
    ];
    Widget face(String text, String key) => CardFace(
      html: text,
      hasLatex: true,
      revealCloze: true,
      selectable: false,
      textAlign: TextAlign.start,
      cacheKey: key,
      style: style,
    );
    if (paragraphs.length < 2) return face(html, cacheKey);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, paragraph) in paragraphs.indexed) ...[
          if (index > 0) const SizedBox(height: (4 * HsSpace.grid)),
          face(paragraph, '$cacheKey:p$index'),
        ],
      ],
    );
  }

  Widget _figure(PrimerFigureBlock block) => Padding(
    padding: const EdgeInsets.symmetric(vertical: (6 * HsSpace.grid)),
    child: _PrimerFigure(
      svg: block.figure.svg,
      figureKey: ValueKey(
        'recall_primer_extra_figure_${page.nodeId}_${block.index}',
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final module = _module;
    final blocks = layoutPrimerBody(
      page.bodyHtml,
      page.extraFigures,
      sections: true,
    );
    final sections = [
      for (final block in blocks)
        if (block is PrimerTextBlock && block.heading != null) block,
    ];
    final targets = {
      for (final section in sections) section.paragraphNumber!: GlobalKey(),
    };
    var textIndex = 0;
    final bodyStyle = HsType.reading.copyWith(color: HsColors.textSecondary);

    return ColoredBox(
      color: HsColors.canvas,
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              key: PageStorageKey('recall_primer_scroll_${page.nodeId}'),
              padding: EdgeInsets.all(recallPageMargin(context)),
              // Keep section targets mounted so even a distant contents link
              // can scroll directly to its heading.
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(page.title, style: HsType.pushedTitle),
                    if (module != null && module.isNotEmpty) ...[
                      const SizedBox(height: (3 * HsSpace.grid)),
                      Text(
                        module,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: HsColors.textMuted,
                        ),
                      ),
                    ],
                    if (sections.isNotEmpty) ...[
                      const SizedBox(height: HsSpace.titleToContent),
                      Wrap(
                        key: const Key('recall_primer_contents'),
                        spacing: HsSpace.relatedLines,
                        children: [
                          for (final section in sections)
                            TextButton(
                              onPressed: () {
                                final target = targets[section.paragraphNumber]!
                                    .currentContext;
                                if (target != null) {
                                  Scrollable.ensureVisible(
                                    target,
                                    duration: HouseMotion.duration(
                                      context,
                                      HsMotion.base,
                                    ),
                                  );
                                }
                              },
                              child: Text(section.heading!),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: HsSpace.betweenSections),
                    KeyedSubtree(
                      key: const Key('recall_primer_hero'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (page.figureSvg case final figureSvg?)
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: (6 * HsSpace.grid),
                              ),
                              child: _PrimerFigure(
                                svg: figureSvg,
                                figureKey: ValueKey(
                                  'recall_primer_figure_${page.nodeId}',
                                ),
                              ),
                            ),
                          for (final block in blocks)
                            if (block is PrimerFigureBlock)
                              _figure(block)
                            else if (block is PrimerTextBlock) ...[
                              if (block.heading != null)
                                Padding(
                                  key: targets[block.paragraphNumber],
                                  padding: const EdgeInsets.only(
                                    top: (6 * HsSpace.grid),
                                    bottom: (3 * HsSpace.grid),
                                  ),
                                  child: Semantics(
                                    header: true,
                                    child: Text(
                                      block.heading!,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleLarge,
                                    ),
                                  ),
                                ),
                              _body(
                                block.html,
                                page.extraFigures.isEmpty && sections.isEmpty
                                    ? 'primer:${page.nodeId}'
                                    : 'primer:${page.nodeId}:${textIndex++}',
                                bodyStyle,
                              ),
                            ],
                        ],
                      ),
                    ),
                    // Feedback follows the last paragraph, where reading ends.
                    if (context
                            .dependOnInheritedWidgetOfExactType<
                              PrimerFeedbackScope
                            >()
                        case final scope?) ...[
                      const SizedBox(height: (4 * HsSpace.grid)),
                      _PageFeedback(
                        key: ValueKey((scope.service, page.nodeId)),
                        service: scope.service,
                        node: page.nodeId,
                      ),
                    ],
                    const SizedBox(height: HsSpace.betweenSections),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A primer figure. The scroll view gives no height bound, and an unbounded
/// SvgPicture asserts in layout — pin the figure to the spec's ~600x360 canvas
/// ratio and let BoxFit.contain letterbox any other aspect, so it always fits
/// the screen width. Tapping it opens it large with pinch-zoom; Back closes
/// it. Markup that fails to parse renders nothing instead of breaking the page.
class _PrimerFigure extends StatelessWidget {
  final String svg;
  final Key figureKey;

  const _PrimerFigure({required this.svg, required this.figureKey});

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Open figure large',
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => FigureZoomScreen(svg: svg)),
      ),
      child: AspectRatio(
        aspectRatio: 600 / 360,
        child: SvgPicture.string(
          svg,
          key: figureKey,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    ),
  );
}

/// One figure on its own screen, fitted to it; pinch zooms and drags pan.
class FigureZoomScreen extends StatelessWidget {
  final String svg;

  const FigureZoomScreen({super.key, required this.svg});

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: HsColors.canvas,
    appBar: AppBar(
      backgroundColor: HsColors.canvas,
      foregroundColor: HsColors.textPrimary,
      elevation: 0,
      title: const Text('Figure'),
    ),
    body: SafeArea(
      child: InteractiveViewer(
        key: const Key('recall_figure_zoom'),
        maxScale: 5,
        child: SizedBox.expand(
          child: SvgPicture.string(
            svg,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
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
    Widget button(
      String label,
      IconData icon,
      bool selected,
      VoidCallback tap,
    ) => Semantics(
      selected: selected,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: selected ? HsColors.accent : HsColors.textSecondary,
          backgroundColor: selected ? HsColors.accentWash : null,
        ),
        onPressed: enabled ? tap : null,
        icon: Icon(icon, size: 18),
        label: Text(label),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 2 * HsSpace.grid),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: HsSpace.grid,
            children: [
              button(
                'Helpful',
                Icons.thumb_up_outlined,
                reason == 'helpful',
                () => choose('helpful'),
              ),
              button(flag ?? 'Flag', Icons.flag_outlined, flag != null, () {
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
              children: [
                for (final item in reasons.entries)
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: enabled ? () => choose(item.key) : null,
                    child: Text(item.value),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
