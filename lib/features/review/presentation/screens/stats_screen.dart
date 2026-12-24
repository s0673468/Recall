import 'dart:async';

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_link.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../navigation/recall_page_route.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../application/review_controller.dart';
import '../../application/stats_service.dart';
import '../../data/recall_api.dart';
import '../../domain/memory_trend.dart';
import '../../domain/stats_models.dart';
import '../../domain/study_day.dart';
import '../widgets/memory_chart.dart';
import 'primer_screen.dart';

typedef _Weak = List<({NodeRetention node, ConceptPage page})>;
typedef _Topics = ({_Weak weak, List<ConceptNodeInfo> nodes});

/// Answers one question, "am I remembering more?", in a sentence and a line.
/// Below it, the topics that would help most to read again.
class StatsScreen extends StatefulWidget {
  final RecallApi api;
  final ReviewController controller;
  final DateTime Function() clock;

  const StatsScreen({
    super.key,
    required this.api,
    required this.controller,
    this.clock = DateTime.now,
  });

  @override
  State<StatsScreen> createState() => StatsScreenState();
}

class StatsScreenState extends State<StatsScreen> {
  late final StatsService _service = StatsService(widget.api);
  late Future<MemoryTrend> _trend;
  late Future<_Topics> _topics;

  /// The week under his finger on the line.
  final _looked = ValueNotifier<MemoryPoint?>(null);

  @override
  void dispose() {
    _looked.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  /// The two halves load on their own: a failed topic list can't hide the
  /// answer, and the other way round.
  void _fetch({bool refresh = false}) {
    final now = widget.clock();
    final log = _service.loadReviewLog(refresh: refresh);
    _trend = log.then((log) => _measure(log, now));
    _topics = () async {
      final (reviews, tags, nodes, pages) = await (
        log,
        _service.loadNoteTags(refresh: refresh),
        _service.loadConceptNodes(refresh: refresh),
        _service.loadConceptPages(refresh: refresh),
      ).wait;
      final ranked = StatsService.computeNodeRetention(
        reviewLog: reviews,
        noteTags: tags,
        conceptNodes: nodes,
        now: now,
      ).ranked;
      final byNode = {for (final page in pages) page.nodeId: page};
      return (
        weak: [
          for (final node in ranked)
            if (byNode[node.nodeId] case final page? when node.againCount >= 2)
              (node: node, page: page),
        ].take(4).toList(),
        nodes: nodes,
      );
    }();
    _trend.ignore();
    _topics.ignore();
  }

  /// The whole history is walked once; a revisit with the same history and day
  /// reuses the result.
  ({List<ReviewLogEntry> log, DateTime day, MemoryTrend trend})? _measured;

  MemoryTrend _measure(List<ReviewLogEntry> log, DateTime now) {
    final day = StudyDay.start(now);
    final known = _measured;
    if (known != null && identical(known.log, log) && known.day == day) {
      return known.trend;
    }
    final trend = MemoryTrend.of(log, now: now);
    _measured = (log: log, day: day, trend: trend);
    return trend;
  }

  /// Tab revisits reuse fresh shared data; pulling down reads the server.
  Future<void> reload({bool refresh = false}) async {
    setState(() => _fetch(refresh: refresh));
    for (final part in [_trend, _topics]) {
      try {
        await part;
      } catch (_) {}
    }
  }

  void _open(ConceptPage page, List<ConceptNodeInfo> nodes) {
    unawaited(widget.controller.store.primerOpened(page.nodeId));
    Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: recallRunsAsNativeIos(),
        builder: (_) =>
            PrimerScreen(page: page, conceptNodes: nodes, tryIt: true),
      ),
    );
  }

  /// What the number means, against where the line starts.
  static String _meaning(MemoryTrend trend) {
    final before = trend.before.ofHundred;
    if (before == null) return 'Too early to compare with before.';
    final then = _months[trend.before.day.month - 1];
    return switch (trend.direction) {
      MemoryDirection.more =>
        'You’re remembering more. In $then it was\u00A0$before.',
      MemoryDirection.less =>
        'You’re remembering a little less. In $then it was\u00A0$before.',
      _ => 'You’re remembering as much as in\u00A0$then.',
    };
  }

  static const _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final spread = BookLayout.isSpread(context);
    return FutureBuilder<MemoryTrend>(
      future: _trend,
      builder: (context, snapshot) {
        final trend = snapshot.data;
        final failed =
            snapshot.hasError &&
            snapshot.connectionState == ConnectionState.done;
        return BookSpread(
          storageKey: 'recall_stats',
          top: spread ? null : 16,
          onRefresh: () => reload(refresh: true),
          left: failed
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        'Couldn’t load your history.',
                        style: HsType.section,
                      ),
                    ),
                    const SizedBox(height: 12),
                    BookLink(
                      key: const Key('recall_stats_retry'),
                      label: 'Try again',
                      onTap: () => unawaited(reload(refresh: true)),
                    ),
                  ],
                )
              : trend == null
              ? Semantics(label: 'Loading', child: const SizedBox(height: 1))
              : trend.now.ofHundred == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const BookStatement('Too early to tell.'),
                    const SizedBox(height: 14),
                    Text(
                      'After a few weeks of studying, this page shows whether '
                      'more of it stays with you.',
                      style: RecallType.say(palette.soft),
                    ),
                  ],
                )
              : ValueListenableBuilder(
                  valueListenable: _looked,
                  builder: (context, looked, _) => _Number(
                    value: (looked ?? trend.now).ofHundred!,
                    when: looked == null || looked == trend.now
                        ? 'In the last four weeks'
                        : 'In the four weeks to ${looked.day.day} '
                              '${_months[looked.day.month - 1]}',
                    meaning: _meaning(trend),
                  ),
                ),
          right: [
            if (trend != null && trend.now.rate != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: spread ? 0 : 32),
                  child: MemoryChart(
                    trend: trend,
                    onLook: (week) => _looked.value = week,
                  ),
                ),
              ),
            SliverToBoxAdapter(child: _reread(spread)),
          ],
        );
      },
    );
  }

  Widget _reread(bool spread) => FutureBuilder<_Topics>(
    future: _topics,
    builder: (context, snapshot) {
      final data = snapshot.data;
      if (data == null || data.weak.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const BookLabel('Worth reading again', top: 36),
          for (final (:node, :page) in data.weak)
            BookEntry(
              key: ValueKey('recall_concept_primer_${node.nodeId}'),
              title: page.title,
              book: true,
              line: false,
              note: 'Missed ${node.againCount} of ${node.reviews}',
              onTap: () => _open(page, data.nodes),
            ),
        ],
      );
    },
  );
}

/// The answer in one number, large and thin, and what it means.
class _Number extends StatelessWidget {
  const _Number({
    required this.value,
    required this.when,
    required this.meaning,
  });

  final int value;
  final String when;
  final String meaning;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      container: true,
      header: true,
      label:
          '$when, $value of every 100 cards came back right. '
          '$meaning',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(when, style: RecallType.say(palette.soft)),
          HouseBigNumber(value: '$value', unit: 'of 100 cards came back'),
          const SizedBox(height: 14),
          HundredCards(cameBack: value),
          const SizedBox(height: 22),
          Text(meaning, style: RecallType.lead(palette.ink)),
        ],
      ),
    );
  }
}
