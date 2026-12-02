import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

/// Stats uses the same numeric rhythm and activity ramp in every section.
abstract final class StatsChartStyles {
  static const caption = HsType.caption;
  static const value = HsType.numeral;

  /// Four clearly separate steps from faint to full, over an empty-day
  /// square that matches raised surfaces.
  static Color activity(int level) => level <= 0
      ? HsColors.raised
      : HsChart.series.first.withValues(
          alpha: const [0.22, 0.45, 0.70, 1.0][(level - 1).clamp(0, 3)],
        );
}

/// Both strings take part in layout, so selection never moves the chart.
/// The reserved text wraps naturally with the user's text size.
class StatsChartReadout extends StatelessWidget {
  final String placeholder;
  final String? value;
  final String? reservedValue;
  const StatsChartReadout({
    super.key,
    required this.placeholder,
    this.value,
    this.reservedValue,
  });

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.centerLeft,
    children: [
      ExcludeSemantics(
        child: Opacity(
          opacity: 0,
          child: Text(placeholder, style: StatsChartStyles.caption),
        ),
      ),
      // Reserve a full date and count as well as the prompt at every width.
      if (reservedValue != null)
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(reservedValue!, style: StatsChartStyles.caption),
          ),
        ),
      Text(value ?? placeholder, style: StatsChartStyles.caption),
    ],
  );
}

/// Keeps the exact final geometry while exposing a single loading summary.
class StatsSkeleton extends StatelessWidget {
  final Widget child;
  final int columns;
  const StatsSkeleton({super.key, required this.child, this.columns = 1});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ExcludeFocus(
      child: IgnorePointer(
        child: Stack(
          children: [
            Opacity(opacity: 0, child: child),
            Positioned.fill(
              child: Row(
                children: [
                  for (var i = 0; i < columns; i++) ...[
                    if (i > 0) const SizedBox(width: HsSpace.titleToContent),
                    Expanded(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: HsColors.raised,
                          borderRadius: BorderRadius.circular(HsRadius.chip),
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
