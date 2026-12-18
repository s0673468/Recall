import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../application/practice_service.dart';
import '../../application/review_controller.dart';
import '../../data/recall_api.dart';
import '../../domain/study_day.dart';
import '../screens/primer_screen.dart';
import 'card_face.dart';

class PracticeSection extends StatefulWidget {
  const PracticeSection({
    super.key,
    required this.controller,
    required this.api,
    required this.now,
    this.refreshKey,
  });
  final ReviewController controller;
  final RecallApi api;
  final DateTime now;
  final Object? refreshKey;

  @override
  State<PracticeSection> createState() => _PracticeSectionState();
}

class _PracticeSectionState extends State<PracticeSection> {
  late Future<List<PracticeTopic>> _topics;
  int? _deck;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _deck = widget.controller.state.deckFilter;
    _topics = loadPractice(
      api: widget.api,
      controller: widget.controller,
      now: widget.now,
    );
  }

  @override
  void didUpdateWidget(PracticeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.api != oldWidget.api ||
        widget.controller != oldWidget.controller ||
        widget.refreshKey != oldWidget.refreshKey ||
        _deck != widget.controller.state.deckFilter ||
        !StudyDay.contains(oldWidget.now, widget.now)) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<PracticeTopic>>(
    future: _topics,
    builder: (context, snapshot) {
      final topics = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done ||
          topics == null ||
          topics.isEmpty) {
        return const SizedBox.shrink();
      }
      return ConceptPractice(
        key: ObjectKey(topics),
        topics: topics,
        onRead: (topic) {
          widget.controller.store.primerOpened(topic.page.nodeId);
          Navigator.of(context).push(
            buildRecallPageRoute<void>(
              nativeIos: recallRunsAsNativeIos(),
              builder: (_) =>
                  PrimerScreen(page: topic.page, conceptNodes: [topic.node]),
            ),
          );
        },
      );
    },
  );
}

class ConceptPractice extends StatefulWidget {
  const ConceptPractice({
    super.key,
    required this.topics,
    required this.onRead,
  });
  final List<PracticeTopic> topics;
  final ValueChanged<PracticeTopic> onRead;

  @override
  State<ConceptPractice> createState() => _ConceptPracticeState();
}

class _ConceptPracticeState extends State<ConceptPractice> {
  int _topic = 0;
  int _card = 0;
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final topic = widget.topics[_topic];
    final card = topic.cards[_card];
    final last = _card == topic.cards.length - 1;
    return Padding(
      padding: const EdgeInsets.only(top: HsSpace.titleToContent),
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
              if (widget.topics.length > 1)
                Text(
                  '${_topic + 1} of ${widget.topics.length}',
                  style: HsType.supporting,
                ),
            ],
          ),
          const SizedBox(height: HsSpace.relatedLines),
          Text(
            topic.node.title.trim().isEmpty
                ? topic.page.title
                : topic.node.title,
            style: HsType.section,
          ),
          const SizedBox(height: HsSpace.titleToContent),
          Semantics(
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                CardFace(
                  html: card.front,
                  previousCardFields: const [],
                  hasLatex: card.hasLatex,
                  latexSvg: card.latexSvg,
                  style: HsType.body,
                  textAlign: TextAlign.start,
                  revealCloze: _revealed,
                  selectable: false,
                ),
                if (_revealed && card.back.trim().isNotEmpty) ...[
                  const SizedBox(height: HsSpace.titleToContent),
                  CardFace(
                    html: card.back,
                    previousCardFields: [card.front],
                    hasLatex: card.hasLatex,
                    style: HsType.body,
                    textAlign: TextAlign.start,
                    revealCloze: true,
                    selectable: false,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: HsSpace.titleToContent),
          Wrap(
            spacing: HsSpace.relatedLines,
            runSpacing: HsSpace.grid,
            children: [
              FilledButton(
                onPressed: () {
                  if (!_revealed) {
                    setState(() => _revealed = true);
                  } else if (!last) {
                    setState(() {
                      _card++;
                      _revealed = false;
                    });
                  } else {
                    widget.onRead(topic);
                  }
                },
                child: Text(
                  !_revealed
                      ? 'Show answer'
                      : last
                      ? 'Read explanation'
                      : 'Next card',
                ),
              ),
              if (widget.topics.length > 1)
                TextButton(
                  onPressed: () => setState(() {
                    _topic = (_topic + 1) % widget.topics.length;
                    _card = 0;
                    _revealed = false;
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
