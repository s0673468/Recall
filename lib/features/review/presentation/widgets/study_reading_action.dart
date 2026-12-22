import 'package:flutter/material.dart';

import '../../../../navigation/recall_page_route.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/stats_service.dart';
import '../../data/local_review_store.dart';
import '../../data/recall_api.dart';
import '../../domain/concept_attribution.dart';
import '../../domain/stats_models.dart';
import '../screens/primer_screen.dart';

typedef OpenExplainer =
    void Function(ConceptPage page, List<ConceptNodeInfo> nodes);

/// The way from an answer to the page that explains it. The retained Study
/// controller owns the card; opening a page and coming back never rates it.
class StudyReadingAction extends StatefulWidget {
  final RecallApi api;
  final LocalReviewStore? store;
  final String? tags;
  final bool nativeIos;

  /// Opens the page beside the card when there is a facing page to put it on.
  final OpenExplainer? onOpen;

  const StudyReadingAction({
    super.key,
    required this.api,
    this.store,
    required this.tags,
    required this.nativeIos,
    this.onOpen,
  });

  @override
  State<StudyReadingAction> createState() => StudyReadingActionState();
}

class StudyReadingActionState extends State<StudyReadingAction> {
  late Future<({List<ConceptPage> pages, List<ConceptNodeInfo> nodes})> _data;
  VoidCallback? _openFirst;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant StudyReadingAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.api != oldWidget.api) _load();
  }

  void _load() {
    final service = StatsService(widget.api);
    _data =
        Future.wait<Object>([
          service.loadConceptPages(),
          // Module labels are optional when the library is available offline.
          service.loadConceptNodes().catchError((_) => <ConceptNodeInfo>[]),
        ]).then(
          (data) => (
            pages: data[0] as List<ConceptPage>,
            nodes: data[1] as List<ConceptNodeInfo>,
          ),
        );
  }

  /// The keyboard's way in; does nothing while no page belongs to the card.
  void openFirst() => _openFirst?.call();

  Future<void> _open(ConceptPage page, List<ConceptNodeInfo> nodes) async {
    widget.store?.primerOpened(page.nodeId);
    if (widget.onOpen case final open?) return open(page, nodes);
    await Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: widget.nativeIos,
        builder: (_) =>
            PrimerScreen(page: page, conceptNodes: nodes, fromCard: true),
      ),
    );
  }

  @override
  Widget build(
    BuildContext context,
  ) => FutureBuilder<({List<ConceptPage> pages, List<ConceptNodeInfo> nodes})>(
    future: _data,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final pages = data == null || snapshot.hasError
          ? const <ConceptPage>[]
          : ConceptAttribution.readingPages(widget.tags, data.pages);
      _openFirst = pages.isEmpty ? null : () => _open(pages.first, data!.nodes);
      if (pages.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, page) in pages.indexed)
              BookLink(
                key: index == 0 ? const Key('recall_read_explanation') : null,
                label: 'Read: ${page.title}',
                onTap: () => _open(page, data!.nodes),
              ),
          ],
        ),
      );
    },
  );
}

/// Words to tap inside a page: ink on a yellow line.
class BookLink extends StatelessWidget {
  const BookLink({
    super.key,
    required this.label,
    required this.onTap,
    this.color,
    this.line,
  });

  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final Color? line;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: 1,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: line ?? palette.accent, width: 2),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 1),
                child: Text(
                  label,
                  style: RecallType.ui(color ?? palette.ink, size: 17),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
