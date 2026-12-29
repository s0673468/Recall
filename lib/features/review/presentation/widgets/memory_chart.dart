import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../domain/memory_trend.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];

/// The family's sea line with a scale beside it: of every 100 cards, how many
/// came back. The number above follows his finger along it.
class MemoryChart extends StatefulWidget {
  const MemoryChart({
    super.key,
    required this.trend,
    this.height = 220,
    this.onLook,
  });

  final MemoryTrend trend;
  final double height;

  /// The week under his finger, and null once he lets go.
  final ValueChanged<MemoryPoint?>? onLook;

  @override
  State<MemoryChart> createState() => _MemoryChartState();
}

class _MemoryChartState extends State<MemoryChart>
    with SingleTickerProviderStateMixin {
  int? _picked;
  _Plot? _plot;

  /// Waits by itself while the page is kept behind another one.
  late final _draw = AnimationController(vsync: this, duration: HsMotion.draw);
  late final _progress = CurvedAnimation(
    parent: _draw,
    curve: HouseMotion.standard,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_draw.value > 0 || _draw.isAnimating) return;
    HouseMotion.isDisabled(context) ? _draw.value = 1 : _draw.forward();
  }

  @override
  void dispose() {
    _progress.dispose();
    _draw.dispose();
    super.dispose();
  }

  void _pick(double x, _Plot plot) {
    final points = widget.trend.points;
    int? best;
    for (final (i, at) in plot.spots.indexed) {
      if (at == null) continue;
      if (best == null ||
          (at.dx - x).abs() < (plot.spots[best]!.dx - x).abs()) {
        best = i;
      }
    }
    if (best == _picked || best == null) return;
    setState(() => _picked = best);
    if (recallRunsAsNativeMobile()) unawaited(HapticFeedback.selectionClick());
    widget.onLook?.call(points[best]);
  }

  void _release() {
    if (_picked == null) return;
    setState(() => _picked = null);
    widget.onLook?.call(null);
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.trend.points;
    final known = points.where((point) => point.rate != null);
    if (known.isEmpty) return const SizedBox.shrink();
    return Semantics(
      image: true,
      label:
          'Out of every 100 cards you remembered ${known.first.ofHundred} in '
          '${_months[known.first.day.month - 1]} and '
          '${known.last.ofHundred} now.',
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, widget.height);
          final scale = math.min(
            MediaQuery.textScalerOf(context).scale(15) / 15,
            1.4,
          );
          final existing = _plot;
          final plot =
              (existing != null &&
                  existing.points == points &&
                  existing.size == size &&
                  existing.scale == scale)
              ? existing
              : (_plot = _Plot(points, size, scale, _progress));
          return MouseRegion(
            onHover: (event) => _pick(event.localPosition.dx, plot),
            onExit: (_) => _release(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition.dx, plot),
              onTapUp: (_) => _release(),
              onTapCancel: _release,
              onHorizontalDragUpdate: (d) => _pick(d.localPosition.dx, plot),
              onHorizontalDragEnd: (_) => _release(),
              onHorizontalDragCancel: _release,
              child: CustomPaint(
                size: plot.size,
                painter: _ScalePainter(plot),
                foregroundPainter: _PickedPainter(plot, _picked),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    0,
                    plot.top,
                    plot.size.width - plot.area.width,
                    plot.bottom,
                  ),
                  child: CustomPaint(size: plot.area, painter: plot.line),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Where things go. The scale starts at the ten below his lowest four weeks,
/// and the lines carry their numbers, so a small change stays visible without
/// looking like a big one.
class _Plot {
  _Plot(this.points, this.size, this.scale, Animation<double> drawn)
    : top = 34 * scale,
      bottom = 30 * scale {
    final rates = points.map((point) => point.rate).nonNulls;
    final low = rates.isEmpty ? .8 : rates.reduce(math.min);
    floor = math.min((low * 10 - .2).floor() / 10, .8).clamp(0, .8);
    edge = size.width - 34 * scale;
    area = Size(edge, size.height - top - bottom);
    line = HouseSeaLinePainter(
      progress: drawn,
      values: [for (final point in points) point.rate],
      low: floor,
      high: 1,
    );
    spots = [for (final at in line.points(area)) at?.translate(0, top)];
  }

  final List<MemoryPoint> points;
  final Size size;
  final double scale, top, bottom;
  late final double floor, edge;
  late final Size area;
  late final HouseSeaLinePainter line;

  /// Every week on the whole chart; null where too little is known.
  late final List<Offset?> spots;

  /// The line stops short of the rules, so its last point has room to glow.
  double x(int i) => (edge - HsChart.glowRadius) * i / (points.length - 1);

  double y(double rate) =>
      top + area.height * (1 - (rate - floor) / (1 - floor));

  TextPainter text(String text, TextStyle style) => TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.linear(scale),
  )..layout();

  bool same(_Plot old) =>
      old.points == points && old.size == size && old.scale == scale;
}

final _hair = Paint()
  ..color = HsChart.gridline
  ..strokeWidth = HsStroke.rule;

/// The rules with their numbers, and the months.
class _ScalePainter extends CustomPainter {
  const _ScalePainter(this.plot);

  final _Plot plot;

  static final _style = HsType.supporting.copyWith(color: HsColors.quiet);

  @override
  void paint(Canvas canvas, Size size) {
    final middle = (1 + plot.floor) / 2;
    for (final rate in [
      plot.floor,
      if ((middle * 10).roundToDouble() == middle * 10) middle,
      1.0,
    ]) {
      final y = plot.y(rate);
      canvas.drawLine(Offset(0, y), Offset(plot.edge, y), _hair);
      final label = plot.text('${(rate * 100).round()}', _style);
      label.paint(
        canvas,
        Offset(size.width - label.width, y - label.height / 2),
      );
    }

    // Every month, or every other one when they would crowd each other.
    final points = plot.points;
    final months = [
      for (var i = 1; i < points.length; i++)
        if (points[i].day.month != points[i - 1].day.month) i,
    ];
    final room = plot.edge / math.max(months.length, 1);
    final each = room < 64 * plot.scale ? 2 : 1;
    for (var n = (months.length - 1) % each; n < months.length; n += each) {
      final month = _months[points[months[n]].day.month - 1];
      final label = plot.text(month.substring(0, 3), _style);
      final x = plot.x(months[n]);
      if (x + label.width > plot.edge) continue;
      label.paint(canvas, Offset(x, size.height - label.height));
    }
  }

  @override
  bool shouldRepaint(_ScalePainter old) => !old.plot.same(plot);
}

/// The week he points at. Its number and date are in the words above.
class _PickedPainter extends CustomPainter {
  const _PickedPainter(this.plot, this.picked);

  final _Plot plot;
  final int? picked;

  static final _nowPaint = Paint()..color = HsChart.now;

  @override
  void paint(Canvas canvas, Size size) {
    final picked = this.picked;
    if (picked == null || picked >= plot.points.length) return;
    final at = plot.spots[picked];
    if (at == null) return;
    canvas
      ..drawLine(
        Offset(at.dx, plot.top),
        Offset(at.dx, size.height - plot.bottom),
        _hair,
      )
      ..drawCircle(at, HsChart.nowRadius, _nowPaint);
  }

  @override
  bool shouldRepaint(_PickedPainter old) =>
      old.picked != picked || !old.plot.same(plot);
}

/// A hundred cards side by side. The ones that came back are lit.
class HundredCards extends StatelessWidget {
  const HundredCards({super.key, required this.cameBack});

  final int cameBack;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: cameBack.toDouble()),
    duration: HouseMotion.duration(context, HouseMotion.slow),
    curve: HouseMotion.standard,
    builder: (context, lit, _) => CustomPaint(
      size: const Size(double.infinity, 44),
      painter: _HundredPainter(lit),
    ),
  );
}

class _HundredPainter extends CustomPainter {
  const _HundredPainter(this.lit);

  final double lit;

  @override
  void paint(Canvas canvas, Size size) {
    const inRow = 50, gap = 8.0;
    final step = size.width / inRow;
    final wide = math.min(step * .5, 5.0);
    final tall = (size.height - gap) / 2;
    final paint = Paint();
    for (var i = 0; i < 100; i++) {
      paint.color = Color.lerp(
        HsColors.line,
        const Color(0xFF7FA9BA),
        (lit - i).clamp(0.0, 1.0),
      )!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            // From margin to margin.
            i % inRow * (size.width - wide) / (inRow - 1),
            i ~/ inRow * (tall + gap),
            wide,
            tall,
          ),
          Radius.circular(wide / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_HundredPainter old) => old.lit != lit;
}
