import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../domain/stats_models.dart';
import '../screens/primer_screen.dart';

/// Optional practice. Opening a primer never changes a rating or a due date.
class ConceptPractice extends StatefulWidget {
  const ConceptPractice({
    super.key,
    required this.ranked,
    required this.pages,
    required this.nodes,
  });

  final List<NodeRetention> ranked;
  final List<ConceptPage> pages;
  final List<ConceptNodeInfo> nodes;

  @override
  State<ConceptPractice> createState() => _ConceptPracticeState();
}

class _ConceptPracticeState extends State<ConceptPractice> {
  static const _prompts = [
    'Pick a real example. Change one assumption. What do you predict will happen?',
    'Explain this idea without using its name. Which detail gives it away?',
    'Think of a rule that almost works. Can you find a counterexample?',
  ];

  String? _selectedId;

  @override
  Widget build(BuildContext context) {
    final byId = {for (final page in widget.pages) page.nodeId: page};
    final choices = <({NodeRetention node, ConceptPage page})>[];
    for (final node in widget.ranked) {
      final page = byId[node.nodeId];
      if (node.againCount == 0 ||
          page == null ||
          page.bodyHtml.trim().isEmpty) {
        continue;
      }
      choices.add((node: node, page: page));
      if (choices.length == _prompts.length) break;
    }
    if (choices.isEmpty) return const SizedBox.shrink();
    final match = choices.indexWhere((item) => item.node.nodeId == _selectedId);
    final index = match < 0 ? 0 : match;
    final (:node, :page) = choices[index];
    final title = node.title?.trim();
    return Padding(
      padding: const EdgeInsets.only(top: HsSpace.titleToContent),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: HsSpace.relatedLines,
                  children: [
                    Text(
                      '2-minute practice',
                      style: HsType.label.copyWith(color: HsColors.accent),
                    ),
                    if (choices.length > 1)
                      Text(
                        '${index + 1} of ${choices.length}',
                        style: HsType.supporting,
                      ),
                  ],
                ),
                const SizedBox(height: HsSpace.relatedLines),
                Text(
                  title == null || title.isEmpty ? page.title : title,
                  style: HsType.section,
                ),
                const SizedBox(height: HsSpace.grid),
                Text(
                  'Rated Again on ${node.againCount} of ${node.reviews} reviews in 14 days',
                  style: HsType.supporting,
                ),
                const SizedBox(height: 3 * HsSpace.grid),
                Text(_prompts[index], style: HsType.body),
              ],
            ),
          ),
          const SizedBox(height: HsSpace.titleToContent),
          Wrap(
            spacing: HsSpace.relatedLines,
            runSpacing: HsSpace.grid,
            children: [
              FilledButton(
                onPressed: () => Navigator.of(context).push(
                  buildRecallPageRoute<void>(
                    nativeIos: recallRunsAsNativeIos(),
                    builder: (_) =>
                        PrimerScreen(page: page, conceptNodes: widget.nodes),
                  ),
                ),
                child: const Text('Check primer'),
              ),
              if (choices.length > 1)
                TextButton(
                  onPressed: () => setState(() {
                    _selectedId =
                        choices[(index + 1) % choices.length].node.nodeId;
                  }),
                  child: const Text('Next topic'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
