import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../domain/stats_models.dart';
import 'stats_chart_styles.dart';

/// True retention over a chosen window, with the interval cohorts available
/// when the reader wants the underlying detail.
class RetentionPanel extends StatelessWidget {
  final RetentionSummary summary;
  final int windowDays;
  final ValueChanged<int> onWindowChanged;
  final bool hero;
  final bool loading;

  const RetentionPanel({
    super.key,
    required this.summary,
    required this.windowDays,
    required this.onWindowChanged,
    this.hero = false,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: (3 * HsSpace.grid)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: HsSpace.titleToContent,
            runSpacing: HsSpace.relatedLines,
            children: [
              Text(
                'True retention',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              HouseSegmented<int>(
                key: const Key('recall_retention_window'),
                options: const {30: '30 days', 90: '90 days'},
                selected: windowDays,
                onChanged: loading ? null : onWindowChanged,
              ),
            ],
          ),
          const SizedBox(height: HsSpace.titleToContent),
          ...[
            _overall(context),
            const SizedBox(height: (3 * HsSpace.grid)),
            ExpansionTile(
              key: const PageStorageKey('recall_retention_cohorts'),
              maintainState: true,
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(
                bottom: (3 * HsSpace.grid),
              ),
              enabled: !loading,
              title: _placeholder(
                Text(
                  'Young and mature cards',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              children: [
                if (summary.hasCohorts)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final narrow =
                          constraints.maxWidth < 320 ||
                          MediaQuery.textScalerOf(context).scale(14) > 18;
                      final cohorts = [
                        _cohort(
                          context,
                          'Young',
                          summary.youngPassed,
                          summary.youngTotal,
                        ),
                        _cohort(
                          context,
                          'Mature',
                          summary.maturePassed,
                          summary.matureTotal,
                        ),
                      ];
                      if (narrow) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: cohorts,
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final cohort in cohorts) Expanded(child: cohort),
                        ],
                      );
                    },
                  )
                else
                  const Padding(
                    padding: EdgeInsets.only(bottom: (3 * HsSpace.grid)),
                    child: Text(
                      'Young/mature split needs more interval history.',
                      style: TextStyle(color: HsColors.textMuted),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
    return hero ? HousePanel(child: content) : content;
  }

  Widget _overall(BuildContext context) {
    final rate = summary.overallRate ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _placeholder(
          Stack(
            children: [
              ExcludeSemantics(
                child: Opacity(
                  opacity: 0,
                  child: RichText(
                    text: TextSpan(text: '100%', style: _heroStyle),
                    textScaler: MediaQuery.textScalerOf(context),
                  ),
                ),
              ),
              Text(
                HouseFormat.percent(
                  summary.isEmpty ? null : summary.passed * 100 / summary.total,
                ),
                style: _heroStyle,
              ),
            ],
          ),
        ),
        const SizedBox(height: (3 * HsSpace.grid)),
        _placeholder(
          StatsChartReadout(
            placeholder: '000000 of 000000 scheduled reviews remembered.',
            value: summary.isEmpty
                ? 'No reviews in this window yet.'
                : '${summary.passed} of ${summary.total} scheduled reviews remembered.',
          ),
        ),
        const SizedBox(height: (6 * HsSpace.grid)),
        ClipRRect(
          borderRadius: BorderRadius.circular(HsRadius.chip),
          child: LinearProgressIndicator(
            key: const Key('recall_retention_meter'),
            value: rate.clamp(0, 1),
            minHeight: HsProgress.height,
            backgroundColor: HsColors.rule,
            color: HsStatus.success,
            semanticsLabel: 'True retention',
          ),
        ),
      ],
    );
  }

  TextStyle get _heroStyle => hero ? HsType.display : HsType.numeral;

  Widget _placeholder(Widget child) =>
      loading ? StatsSkeleton(child: child) : child;

  Widget _cohort(BuildContext context, String label, int passed, int total) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: (3 * HsSpace.grid)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: HsSpace.relatedLines),
            Text(
              total == 0 ? '—' : '${(passed * 100 / total).round()}%',
              style: StatsChartStyles.value,
            ),
            Text(
              '$total reviews',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );
}
