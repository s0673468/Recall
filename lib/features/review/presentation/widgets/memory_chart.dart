import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../theme/recall_motion.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../domain/memory_trend.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];

/// One line of sea light: of every 100 cards, how many came back. It draws
/// itself the first time it is seen, and its newest point glows, because that
/// one is now. Touch or point at a week to read its number.
class MemoryChart extends StatefulWidget {
  const MemoryChart({super.key, required this.trend});

  final MemoryTrend trend;

  @override
  State<MemoryChart> createState() => _MemoryChartState();
}

class _MemoryChartState extends State<MemoryChart>
    with SingleTickerProviderStateMixin {
  int? _picked;

  /// Waits by itself while the page is kept behind another one.
  late final _draw = AnimationController(vsync: this, duration: HsMotion.draw);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_draw.value > 0 || _draw.isAnimating) return;
    HouseMotion.isDisabled(context) ? _draw.value = 1 : _draw.forward();
  }

  @override
  void dispose() {
    _draw.dispose();
    super.dispose();
  }

  static const _height = 220.0;

  int get _last => widget.trend.points.lastIndexWhere((p) => p.rate != null);

  void _pick(double x, double width) {
    final points = widget.trend.points;
    final plot = _Plot(points, Size(width, _height), 1);
    var best = -1;
    for (var i = 0; i < points.length; i++) {
      if (points[i].rate == null) continue;
      if (best < 0 || (plot.x(i) - x).abs() < (plot.x(best) - x).abs()) {
        best = i;
      }
    }
    if (best >= 0 && best != _picked) setState(() => _picked = best);
  }

  void _release() => setState(() => _picked = null);

  @override
  Widget build(BuildContext context) {
    final points = widget.trend.points;
    if (_last < 0) return const SizedBox.shrink();
    final palette = context.palette;
    final first = points.firstWhere((p) => p.rate != null);
    final shown = points[_picked ?? _last];
    return Semantics(
      image: true,
      label:
          'Out of every 100 cards you remembered ${first.ofHundred} in '
          '${_months[first.day.month - 1]} and '
          '${points[_last].ofHundred} now.',
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return MouseRegion(
            onHover: (event) => _pick(event.localPosition.dx, width),
            onExit: (_) => _release(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition.dx, width),
              onTapUp: (_) => _release(),
              onTapCancel: _release,
              onHorizontalDragUpdate: (d) => _pick(d.localPosition.dx, width),
              onHorizontalDragEnd: (_) => _release(),
              onHorizontalDragCancel: _release,
              child: CustomPaint(
                size: Size(width, _height),
                painter: _MemoryPainter(
                  points: points,
                  shown: points.indexOf(shown),
                  dated: _picked != null,
                  palette: palette,
                  drawn: _draw,
                  scale: math.min(
                    MediaQuery.textScalerOf(context).scale(14) / 14,
                    1.4,
                  ),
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
  _Plot(this.points, this.size, double scale)
    : left = 0,
      right = 34 * scale,
      top = 34 * scale,
      bottom = 30 * scale {
    final rates = [for (final point in points) ?point.rate];
    final low = rates.isEmpty ? .8 : rates.reduce(math.min);
    floor = math.min((low * 10 - .2).floor() / 10, .8).clamp(0, .8);
  }

  final List<MemoryPoint> points;
  final Size size;
  final double left, right, top, bottom;
  late final double floor;

  double x(int i) =>
      left + 6 + (size.width - left - right - 6) * i / (points.length - 1);

  double y(double rate) =>
      top + (size.height - top - bottom) * (1 - (rate - floor) / (1 - floor));
}

class _MemoryPainter extends CustomPainter {
  _MemoryPainter({
    required this.points,
    required this.shown,
    required this.dated,
    required this.palette,
    required this.drawn,
    required this.scale,
  }) : super(repaint: drawn);

  final List<MemoryPoint> points;
  final int shown;
  final bool dated;
  final RecallPalette palette;
  final Animation<double> drawn;
  final double scale;

  TextPainter _text(String text, Color color, {double size = 14}) =>
      TextPainter(
        text: TextSpan(
          text: text,
          style: RecallType.ui(color, size: size * scale),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final plot = _Plot(points, size, scale);
    final hair = Paint()
      ..color = palette.rule
      ..strokeWidth = 1;
    final edge = size.width - plot.right;
    final middle = (1 + plot.floor) / 2;
    for (final rate in [
      plot.floor,
      if ((middle * 10).roundToDouble() == middle * 10) middle,
      1.0,
    ]) {
      final y = plot.y(rate);
      canvas.drawLine(Offset(0, y), Offset(edge, y), hair);
      final label = _text('${(rate * 100).round()}', palette.quiet);
      label.paint(
        canvas,
        Offset(size.width - label.width, y - label.height / 2),
      );
    }

    // Every month, or every other one when they would crowd each other.
    final months = [
      for (var i = 1; i < points.length; i++)
        if (points[i].day.month != points[i - 1].day.month) i,
    ];
    final each = (edge / math.max(months.length, 1)) < 64 * scale ? 2 : 1;
    for (var n = (months.length - 1) % each; n < months.length; n += each) {
      final label = _text(
        _months[points[months[n]].day.month - 1].substring(0, 3),
        palette.quiet,
      );
      final x = plot.x(months[n]);
      if (x + label.width > edge) continue;
      label.paint(canvas, Offset(x, size.height - label.height));
    }

    final line = Path();
    var open = false;
    for (final (i, point) in points.indexed) {
      final rate = point.rate;
      if (rate == null) {
        open = false;
        continue;
      }
      final x = plot.x(i), y = plot.y(rate);
      open ? line.lineTo(x, y) : line.moveTo(x, y);
      open = true;
    }
    final t = RecallMotion.curve.transform(drawn.value);
    canvas
      ..save()
      ..clipRect(
        Rect.fromLTRB(0, 0, plot.x(points.length - 1) * t + 2, size.height),
      )
      ..drawPath(
        line,
        Paint()
          ..shader = LinearGradient(
            colors: [
              palette.sea.withValues(alpha: HsChart.lineStartOpacity),
              palette.sea,
            ],
          ).createShader(Rect.fromLTRB(plot.x(0), 0, edge, 0))
          ..style = PaintingStyle.stroke
          ..strokeWidth = HsChart.lineWidth
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      )
      ..restore();
    if (drawn.value < .6) return;

    final point = points[shown];
    final at = Offset(plot.x(shown), plot.y(point.rate!));
    if (dated) {
      canvas.drawLine(
        Offset(at.dx, plot.top),
        Offset(at.dx, size.height - plot.bottom),
        hair,
      );
    } else {
      const reach = HsChart.glowRadius;
      canvas.drawCircle(
        at,
        reach,
        Paint()
          ..shader = RadialGradient(
            colors: [
              palette.sea.withValues(
                alpha: HsChart.glowOpacity * (drawn.value - .6) / .4,
              ),
              palette.sea.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: at, radius: reach)),
      );
    }
    canvas.drawCircle(at, 5, Paint()..color = palette.now);
    if (!dated) return;
    final value = _text(
      '${point.ofHundred} on ${point.day.day} '
      '${_months[point.day.month - 1].substring(0, 3)}',
      palette.ink,
      size: 15,
    );
    // Above the point, unless the line's own top is in the way.
    final above = at.dy - 12 - value.height;
    value.paint(
      canvas,
      Offset(
        (at.dx - value.width / 2).clamp(0, size.width - value.width),
        above < 0 ? at.dy + 12 : above,
      ),
    );
  }

  @override
  bool shouldRepaint(_MemoryPainter old) =>
      old.points != points ||
      old.shown != shown ||
      old.dated != dated ||
      old.palette != palette ||
      old.scale != scale;
}
