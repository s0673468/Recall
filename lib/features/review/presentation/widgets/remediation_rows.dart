import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../application/remediation_service.dart';
import '../../data/local_review_store.dart';
import '../../data/recall_api.dart';
import '../../domain/stats_models.dart';
import '../screens/primer_screen.dart';

/// The topics to read again, on the last page of a session.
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
        builder: (_) => PrimerScreen(
          page: page,
          conceptNodes: data.conceptNodes,
          tryIt: true,
        ),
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
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const BookLabel('Reread'),
          for (final page in pages)
            BookEntry(
              key: ValueKey('recall_reread_row_${page.nodeId}'),
              title: page.title,
              book: true,
              line: false,
              onTap: () => unawaited(_openPrimer(context, data, page)),
            ),
        ],
      );
    },
  );
}
