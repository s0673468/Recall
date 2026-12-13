import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';
import '../../../../core/widgets/recall_surfaces.dart';
import '../../../../core/navigation/app_switcher.dart';

import '../../application/review_controller.dart';
import '../../application/stats_service.dart';
import '../../data/recall_api.dart';
import '../../domain/stats_models.dart';
import '../widgets/concept_retention_panel.dart';
import '../widgets/concept_practice.dart';
import '../widgets/due_forecast_chart.dart';
import '../widgets/retention_panel.dart';
import '../widgets/review_heatmap.dart';
import '../widgets/stats_chart_styles.dart';

/// The bundled inputs for the Concepts (METIS node-retention) section: the
/// review log, the note guid -> tags map, and the concept metadata.
typedef _ConceptInputs = ({
  List<ReviewLogEntry> log,
  Map<String, String> tags,
  List<ConceptNodeInfo> nodes,
  List<ConceptPage> pages,
});

/// Stats v2: headline tiles, a 26-week review heatmap, a 14-day due forecast,
/// true-retention (30/90d), and METIS concept retention. The chart sections load
/// independently — a failed forecast can't blank the heatmap.
class StatsScreen extends StatefulWidget {
  final RecallApi api;
  final VoidCallback? onOpenSettings;
  final ReviewController controller;

  /// Shared date source for all chart windows; defaults to the local clock.
  final DateTime Function() clock;

  const StatsScreen({
    super.key,
    required this.api,
    this.onOpenSettings,
    required this.controller,
    this.clock = DateTime.now,
  });

  @override
  State<StatsScreen> createState() => StatsScreenState();
}

class StatsScreenState extends State<StatsScreen> {
  late final StatsService _service = StatsService(widget.api);
  late Future<List<ReviewLogEntry>> _reviewLog;
  late Future<List<DateTime>> _dueDates;
  late Future<_ConceptInputs> _conceptData;
  int _retentionWindow = 30;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  List<Future<Object>>? _conceptParts;

  void _fetch({bool refresh = false}) {
    _reviewLog = _service.loadReviewLog(refresh: refresh);
    _dueDates = _service.loadAutomaticDueDates(refresh: refresh);
    // The Concepts section needs the review log plus the node<->card tag map and
    // concept metadata/primers. Start each one-time fetch together and bundle
    // them so the section resolves (and fails) as one unit.
    final parts = <Future<Object>>[
      _reviewLog,
      _service.loadNoteTags(refresh: refresh),
      _service.loadConceptNodes(refresh: refresh),
      _service.loadConceptPages(refresh: refresh),
    ];
    // A tab revisit served entirely from the shared cache keeps the resolved
    // bundle, so the section neither refetches nor flashes its spinner.
    final previous = _conceptParts;
    if (previous != null && _sameInputs(previous, parts)) return;
    _conceptParts = parts;
    _conceptData = () async {
      final results = await Future.wait<Object>(parts);
      return (
        log: results[0] as List<ReviewLogEntry>,
        tags: results[1] as Map<String, String>,
        nodes: results[2] as List<ConceptNodeInfo>,
        pages: results[3] as List<ConceptPage>,
      );
    }();
  }

  /// Tab revisits reuse fresh shared data; pull-to-refresh forces a network
  /// read of every section.
  Future<void> reload({bool refresh = false}) async {
    setState(() => _fetch(refresh: refresh));
    await Future.wait([
      _reviewLog.catchError((_) => <ReviewLogEntry>[]),
      _dueDates.catchError((_) => <DateTime>[]),
      _conceptData.catchError(
        (_) => (
          log: <ReviewLogEntry>[],
          tags: <String, String>{},
          nodes: <ConceptNodeInfo>[],
          pages: <ConceptPage>[],
        ),
      ),
    ]);
  }

  /// Derived chart data, keyed by the exact inputs it was computed from. The
  /// transforms walk the whole review log, so a retention-window change or a
  /// tab revisit that serves the same log must not recompute every section.
  final _derived = <String, ({List<Object?> inputs, Object? value})>{};

  T _derive<T>(
    String key,
    T Function() compute, {
    required List<Object?> inputs,
  }) {
    final hit = _derived[key];
    if (hit != null && _sameInputs(hit.inputs, inputs)) return hit.value as T;
    final value = compute();
    _derived[key] = (inputs: inputs, value: value);
    return value;
  }

  static bool _sameInputs(List<Object?> a, List<Object?> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final today = widget.clock();
    // Every transform below depends on the calendar day only.
    final day = StatsService.dayOnly(today);
    ({List<NodeRetention> ranked, int notEnoughData, int coveredNodeCount})
    concepts(_ConceptInputs data) => _derive(
      'concepts',
      () => StatsService.computeNodeRetention(
        reviewLog: data.log,
        noteTags: data.tags,
        conceptNodes: data.nodes,
        now: today,
      ),
      inputs: [data.log, data.tags, data.nodes, day],
    );
    ({String recall, int reviews, int streak}) tiles(
      List<ReviewLogEntry> log,
    ) => _derive(
      'tiles',
      () => StatsService.tileStats(log, today: today),
      inputs: [log, day],
    );
    return RefreshIndicator(
      onRefresh: () => reload(refresh: true),
      // Eagerly build the small set of sections. Together with maintainState,
      // this attaches every FutureBuilder while its disclosure is closed, so
      // an independent fetch failure always has a listener.
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          0,
          HsSpace.relatedLines,
          0,
          (6 * HsSpace.grid),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RecallTabHeader(
              title: 'Stats',
              onOpenSettings: widget.onOpenSettings,
            ),
            const SizedBox(height: (6 * HsSpace.grid)),
            _asyncSection<List<ReviewLogEntry>>(
              future: _reviewLog,
              label: 'retention',
              builder: (log) => RetentionPanel(
                key: const Key('recall_retention_hero'),
                hero: true,
                summary: _derive(
                  'retention',
                  () => StatsService.computeRetention(
                    log,
                    now: today,
                    windowDays: _retentionWindow,
                  ),
                  inputs: [log, day, _retentionWindow],
                ),
                windowDays: _retentionWindow,
                onWindowChanged: (w) => setState(() => _retentionWindow = w),
              ),
            ),
            const SizedBox(height: (6 * HsSpace.grid)),
            _asyncSection<List<ReviewLogEntry>>(
              future: _reviewLog,
              label: 'history',
              builder: (log) {
                final t = tiles(log);
                return HouseStatStrip(
                  key: const Key('recall_stats_history_strip'),
                  stats: [
                    HouseStat(
                      caption: 'Streak',
                      value: HouseFormat.count(
                        t.streak,
                        unit: t.streak == 1 ? 'day' : 'days',
                      ),
                    ),
                    HouseStat(
                      caption: 'Reviews · 30 days',
                      value: HouseFormat.count(t.reviews),
                    ),
                  ],
                );
              },
            ),
            // The full disclosure below owns the loading and error states.
            FutureBuilder<_ConceptInputs>(
              future: _conceptData,
              builder: (context, snapshot) {
                final data = snapshot.data;
                if (snapshot.connectionState != ConnectionState.done ||
                    data == null) {
                  return const SizedBox.shrink();
                }
                return ConceptPractice(
                  ranked: concepts(data).ranked,
                  pages: data.pages,
                  nodes: data.nodes,
                );
              },
            ),
            const SizedBox(height: HsSpace.titleToContent),
            if (AppSwitcher.isSupported) ...[
              const Divider(height: HsStroke.rule),
              const AppSwitcher(current: HealthWebApp.recall),
            ],
            _disclosure(
              id: 'activity',
              title: 'Activity',
              initiallyExpanded: true,
              child: _asyncSection<List<ReviewLogEntry>>(
                future: _reviewLog,
                label: 'heatmap',
                builder: (log) {
                  final t = tiles(log);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      StatsChartReadout(
                        placeholder: 'Recall over the last 30 days: 100%',
                        value: 'Recall over the last 30 days: ${t.recall}',
                      ),
                      const SizedBox(height: HsSpace.titleToContent),
                      ReviewHeatmap(
                        days: _derive(
                          'heatmap',
                          () => StatsService.buildHeatmap(log, today: today),
                          inputs: [log, day],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            _disclosure(
              id: 'forecast',
              title: 'Work ahead',
              child: _asyncSection<List<DateTime>>(
                future: _dueDates,
                label: 'forecast',
                builder: (due) => DueForecastChart(
                  days: _derive(
                    'forecast',
                    () =>
                        StatsService.buildForecast(due, today: today, days: 15),
                    inputs: [due, day],
                  ),
                ),
              ),
            ),
            _disclosure(
              id: 'concepts',
              title: 'Concepts to reinforce',
              child: _asyncSection<_ConceptInputs>(
                future: _conceptData,
                label: 'concepts',
                builder: (data) {
                  final result = concepts(data);
                  return ConceptRetentionPanel(
                    ranked: result.ranked,
                    notEnoughData: result.notEnoughData,
                    coveredNodeCount: result.coveredNodeCount,
                    totalConcepts: data.nodes.length,
                    conceptPages: data.pages,
                    conceptNodes: data.nodes,
                    reviewLog: data.log,
                    api: widget.api,
                    libraryStore: () => widget.controller.store,
                  );
                },
              ),
            ),
            _disclosure(
              id: 'session',
              title: 'Current session',
              child: ListenableBuilder(
                listenable: widget.controller,
                builder: (context, _) {
                  final s = widget.controller.state;
                  return HouseStatStrip(
                    key: const Key('recall_stats_session_strip'),
                    stats: [
                      HouseStat(
                        caption: 'Reviewed',
                        value: HouseFormat.count(s.reviewedThisSession),
                      ),
                      HouseStat(
                        caption: 'Due now',
                        value: HouseFormat.count(s.dueRemaining),
                      ),
                      HouseStat(
                        caption: 'New left',
                        value: HouseFormat.count(s.newRemaining),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _disclosure({
    required String id,
    required String title,
    required Widget child,
    bool initiallyExpanded = false,
  }) => ExpansionTile(
    key: PageStorageKey('recall_stats_disclosure_$id'),
    maintainState: true,
    initiallyExpanded: initiallyExpanded,
    tilePadding: EdgeInsets.zero,
    childrenPadding: const EdgeInsets.only(bottom: (6 * HsSpace.grid)),
    title: Text(title),
    children: [child],
  );

  /// A section that resolves its own future with isolated loading + error
  /// states, so one failing query can't blank the others.
  Widget _asyncSection<T>({
    required Future<T> future,
    required Widget Function(T data) builder,
    String? label,
  }) {
    return FutureBuilder<T>(
      future: future,
      builder: (context, snap) {
        late final Widget content;
        if (snap.connectionState != ConnectionState.done) {
          content = Semantics(
            key: ValueKey('stats_section_loading_$label'),
            label: 'Loading ${label ?? 'statistics'}',
            child: _loadingSection(label),
          );
        } else if (snap.hasError || !snap.hasData) {
          content = Container(
            key: ValueKey('stats_section_error_$label'),
            width: double.infinity,
            padding: const EdgeInsets.all(HsSpace.titleToContent),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: HsColors.rule)),
            ),
            child: Text(
              'Could not load ${label ?? 'section'}.',
              style: const TextStyle(color: HsColors.textMuted),
            ),
          );
        } else {
          content = KeyedSubtree(
            key: ValueKey('stats_section_content_$label'),
            child: builder(snap.data as T),
          );
        }
        return content;
      },
    );
  }

  Widget _loadingSection(String? label) {
    final today = widget.clock();
    switch (label) {
      case 'retention':
        return RetentionPanel(
          hero: true,
          loading: true,
          summary: const RetentionSummary(
            windowDays: 30,
            total: 0,
            passed: 0,
            youngTotal: 0,
            youngPassed: 0,
            matureTotal: 0,
            maturePassed: 0,
          ),
          windowDays: _retentionWindow,
          onWindowChanged: (_) {},
        );
      case 'history':
        return const StatsSkeleton(
          columns: 2,
          child: HouseStatStrip(
            stats: [
              HouseStat(caption: 'Streak', value: HouseFormat.missing),
              HouseStat(
                caption: 'Reviews · 30 days',
                value: HouseFormat.missing,
              ),
            ],
          ),
        );
      case 'heatmap':
        return StatsSkeleton(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const StatsChartReadout(
                placeholder: 'Recall over the last 30 days: 100%',
                value: 'Recall over the last 30 days: —',
              ),
              const SizedBox(height: HsSpace.titleToContent),
              ReviewHeatmap(days: StatsService.buildHeatmap([], today: today)),
            ],
          ),
        );
      case 'forecast':
        return StatsSkeleton(
          child: DueForecastChart(
            days: StatsService.buildForecast([], today: today, days: 15),
          ),
        );
      default:
        return const StatsSkeleton(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: HsSpace.titleToContent),
            child: Text('Loading statistics', style: StatsChartStyles.caption),
          ),
        );
    }
  }
}
