import 'package:flutter/material.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_link.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/practice_service.dart';
import '../../application/review_controller.dart';
import '../../data/models.dart';
import '../../data/recall_api.dart';
import 'card_face.dart';
import 'card_text.dart';

/// What an explainer needs to end with a card to try.
class PracticeScope extends InheritedWidget {
  const PracticeScope({
    super.key,
    required this.controller,
    required this.api,
    this.clock = DateTime.now,
    required super.child,
  });

  final ReviewController controller;
  final RecallApi api;
  final DateTime Function() clock;

  static PracticeScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PracticeScope>();

  @override
  bool updateShouldNotify(PracticeScope old) =>
      controller != old.controller || api != old.api;
}

/// A card he keeps missing about this topic, right after reading about it.
/// Nothing here is saved: it never counts as a review.
class TryIt extends StatefulWidget {
  const TryIt({super.key, required this.practice, required this.nodeId});

  final PracticeScope practice;
  final String nodeId;

  @override
  State<TryIt> createState() => _TryItState();
}

class _TryItState extends State<TryIt> {
  List<ReviewCard> _cards = const [];
  int _index = 0;
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final topics = await loadPractice(
        api: widget.practice.api,
        controller: widget.practice.controller,
        now: widget.practice.clock(),
        nodeId: widget.nodeId,
      );
      if (mounted && topics.isNotEmpty) {
        setState(() => _cards = topics.first.cards);
      }
    } catch (_) {
      // The explainer is complete without it.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_cards.isEmpty) return const SizedBox.shrink();
    final palette = context.palette;
    final card = _cards[_index];
    final last = _index == _cards.length - 1;
    return Padding(
      padding: const EdgeInsets.only(top: 44),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Try it',
              style: BookLayout.reading(context, RecallType.heading(palette)),
            ),
          ),
          const SizedBox(height: 10),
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
                  style: BookLayout.reading(context, RecallType.lede(palette)),
                  textAlign: TextAlign.start,
                  revealCloze: _revealed,
                  selectable: false,
                ),
                if (_revealed) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: ColoredBox(
                      color: palette.rule,
                      child: const SizedBox(height: 1),
                    ),
                  ),
                  CardAnswer(card: card),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: !_revealed
                ? BookLink(
                    label: 'Show answer',
                    onTap: () => setState(() => _revealed = true),
                  )
                : last
                ? const SizedBox.shrink()
                : BookLink(
                    label: 'Another one',
                    onTap: () => setState(() {
                      _index++;
                      _revealed = false;
                    }),
                  ),
          ),
        ],
      ),
    );
  }
}
