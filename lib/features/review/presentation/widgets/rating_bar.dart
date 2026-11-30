import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';
import 'package:fsrs/fsrs.dart' show Rating;

/// The four recall ratings and their next intervals, when available.
class RatingBar extends StatelessWidget {
  final ValueChanged<Rating> onRate;
  final bool enabled;
  final Map<Rating, Duration> intervals;

  const RatingBar({
    super.key,
    required this.onRate,
    this.enabled = true,
    this.intervals = const {},
  });

  static const List<(Rating, String, Color)> _defs = [
    (Rating.again, 'Again', HsStatus.danger),
    (Rating.hard, 'Hard', HsColors.textSecondary),
    (Rating.good, 'Good', HsColors.accent),
    (Rating.easy, 'Easy', HsStatus.success),
  ];

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (context, constraints) {
        final useGrid = constraints.maxWidth < 340 || textScale > 1.3;
        if (!useGrid) {
          return Row(
            children: [
              for (final (rating, label, color) in _defs) ...[
                Expanded(child: _button(context, rating, label, color)),
                if (rating != Rating.easy)
                  const SizedBox(width: (3 * HsSpace.grid)),
              ],
            ],
          );
        }

        final buttonWidth = (constraints.maxWidth - (3 * HsSpace.grid)) / 2;
        return Wrap(
          spacing: (3 * HsSpace.grid),
          runSpacing: (3 * HsSpace.grid),
          children: [
            for (final (rating, label, color) in _defs)
              SizedBox(
                width: buttonWidth,
                child: _button(context, rating, label, color),
              ),
          ],
        );
      },
    );
  }

  Widget _button(
    BuildContext context,
    Rating rating,
    String label,
    Color color,
  ) {
    final primary = rating == Rating.good;
    final interval = intervals[rating];
    final labelColor = !enabled
        ? HsColors.textDisabled
        : (primary ? HsColors.onAccent : color);
    final intervalColor = !enabled || primary ? labelColor : HsColors.textMuted;
    return FilledButton(
      onPressed: enabled ? () => onRate(rating) : null,
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, HsLayout.touchTarget),
        backgroundColor: primary ? HsColors.accent : Colors.transparent,
        foregroundColor: primary ? HsColors.canvas : color,
        padding: const EdgeInsets.all(HsSpace.relatedLines),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(HsRadius.control),
          side: BorderSide(
            color: primary ? HsColors.accent : HsColors.controlOutline,
          ),
        ),
      ),
      child: Semantics(
        label: interval == null
            ? label
            : '$label, next in ${_spoken(interval)}',
        excludeSemantics: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              textAlign: TextAlign.center,
              style: HsType.label.copyWith(color: labelColor),
            ),
            if (interval != null)
              Text(
                HouseFormat.duration(interval),
                softWrap: false,
                style: HsType.caption.copyWith(color: intervalColor),
              )
            else
              // Keep the card in place when an interval becomes available.
              SizedBox(
                height:
                    MediaQuery.textScalerOf(
                      context,
                    ).scale(HsType.caption.fontSize!) *
                    HsType.caption.height!,
              ),
          ],
        ),
      ),
    );
  }

  static String _spoken(Duration interval) {
    String unit(int count, String name) =>
        '$count $name${count == 1 ? '' : 's'}';
    final days = interval.inDays;
    if (days > 0) return unit(days, 'day');
    final hours = interval.inHours;
    final minutes = interval.inMinutes.remainder(60);
    final seconds = interval.inSeconds.remainder(60);
    return [
      if (hours > 0) unit(hours, 'hour'),
      if (minutes > 0) unit(minutes, 'minute'),
      if (seconds > 0 || interval.inMinutes == 0) unit(seconds, 'second'),
    ].join(' ');
  }
}
