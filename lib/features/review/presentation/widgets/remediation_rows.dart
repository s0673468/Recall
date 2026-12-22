import 'dart:async';

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/remediation_service.dart';
import '../../data/local_review_store.dart';
import '../../data/recall_api.dart';
import '../../domain/list_feedback.dart';
import '../../domain/stats_models.dart';
import '../screens/primer_screen.dart';
import 'list_feedback_indicator.dart';

/// The shared presentation for local lapse-remediation rows.
class RemediationRows extends StatelessWidget {
  final List<ConceptPage> pages;
  final ValueChanged<ConceptPage> onTap;
  final Map<String, ListFeedback> feedbackByNode;

  const RemediationRows({
    super.key,
    required this.pages,
    required this.onTap,
    this.feedbackByNode = const {},
  });

  @override
  Widget build(BuildContext context) {
    if (pages.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Reread', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: HsSpace.relatedLines),
        for (final page in pages)
          RereadRow(
            page: page,
            feedback: feedbackByNode[page.nodeId],
            onTap: () => onTap(page),
          ),
      ],
    );
  }
}

class RereadRow extends StatelessWidget {
  final ConceptPage page;
  final VoidCallback onTap;
  final ListFeedback? feedback;

  const RereadRow({
    super.key,
    required this.page,
    required this.onTap,
    this.feedback,
  });

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Container(
        key: ValueKey('recall_reread_row_${page.nodeId}'),
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(
          horizontal: 0,
          vertical: HsSpace.titleToContent,
        ),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: HsColors.rule)),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.refresh_outlined,
              color: HsColors.textMuted,
              size: 18,
            ),
            const SizedBox(width: HsSpace.titleToContent),
            Expanded(
              child: Text(
                page.title,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: HsColors.textPrimary,
                  height: 1.45,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (feedback != null) ...[
              const SizedBox(width: (3 * HsSpace.grid)),
              ListFeedbackIndicator(feedback: feedback!),
              const SizedBox(width: HsSpace.relatedLines),
            ],
            const Icon(
              Icons.chevron_right,
              color: HsColors.textMuted,
              size: 20,
            ),
          ],
        ),
      ),
    ),
  );
}

/// Loads and owns completion for the done-screen version of the rows. ReadScreen
/// already has the same data in hand and uses [RemediationRows] directly.
class RemediationSection extends StatefulWidget {
  final RecallApi api;
  final LocalReviewStore store;
  final int revision;

  const RemediationSection({
    super.key,
    required this.api,
    required this.store,
    this.revision = 0,
  });

  @override
  State<RemediationSection> createState() => _RemediationSectionState();
}

class _RemediationSectionState extends State<RemediationSection> {
  late Future<RemediationData> _data;

  @override
  void initState() {
    super.initState();
    _reload();
    widget.store.completedRemediations.addListener(_onRead);
  }

  void _onRead() => setState(_reload);

  @override
  void dispose() {
    widget.store.completedRemediations.removeListener(_onRead);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant RemediationSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.completedRemediations.removeListener(_onRead);
      widget.store.completedRemediations.addListener(_onRead);
    }
    if (oldWidget.api != widget.api ||
        oldWidget.store != widget.store ||
        oldWidget.revision != widget.revision) {
      _reload();
    }
  }

  void _reload() {
    _data = RemediationService(api: widget.api, store: widget.store).load();
  }

  Future<void> _openPrimer(
    BuildContext context,
    RemediationData data,
    ConceptPage page,
  ) async {
    unawaited(widget.store.primerOpened(page.nodeId));
    await Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: recallRunsAsNativeIos(),
        builder: (_) =>
            PrimerScreen(page: page, conceptNodes: data.conceptNodes),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<RemediationData>(
    future: _data,
    builder: (context, snapshot) {
      if (!snapshot.hasData) return const SizedBox.shrink();
      final data = snapshot.data!;
      final pages = data.visiblePages;
      if (pages.isEmpty) return const SizedBox.shrink();
      final palette = context.palette;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Reread', style: RecallType.ui(palette.onEndpaperSoft)),
          const SizedBox(height: 6),
          for (final page in pages)
            _RereadLine(
              key: ValueKey('recall_reread_row_${page.nodeId}'),
              page: page,
              onTap: () => unawaited(_openPrimer(context, data, page)),
            ),
        ],
      );
    },
  );
}

/// A topic he missed, set as an entry on the coloured page.
class _RereadLine extends StatelessWidget {
  const _RereadLine({super.key, required this.page, required this.onTap});

  final ConceptPage page;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      button: true,
      label: page.title,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: palette.onEndpaper.withValues(alpha: .25)),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              heightFactor: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  page.title,
                  style: RecallType.entry(palette.onEndpaper),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
