import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';

/// The drawing that closes a chapter. A pen hangs from two pendulums and draws
/// until they come to rest: one line, wide at first, then smaller and slower.
/// Every day has its own, and it is the same one all day.
class Tailpiece extends StatefulWidget {
  const Tailpiece({super.key, required this.day, required this.size});

  final DateTime day;
  final double size;

  /// The next one draws itself again, for tests and the photo tool.
  static void resetForTest() => _TailpieceState._seen = null;

  @override
  State<Tailpiece> createState() => _TailpieceState();
}

class _TailpieceState extends State<Tailpiece>
    with SingleTickerProviderStateMixin {
  /// The day whose drawing he has already watched.
  static DateTime? _seen;

  late final _pen = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3400),
  );
  late Pendulums _swing = Pendulums.of(widget.day);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pen.value > 0 || _pen.isAnimating) return;
    if (HouseMotion.isDisabled(context) || _seen == widget.day) {
      _pen.value = 1;
    } else {
      _seen = widget.day;
      _pen.forward();
    }
  }

  @override
  void didUpdateWidget(Tailpiece old) {
    super.didUpdateWidget(old);
    if (old.day != widget.day) _swing = Pendulums.of(widget.day);
  }

  @override
  void dispose() {
    _pen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _TailpiecePainter(_swing, _pen, context.palette.ink),
      ),
    ),
  );
}

/// Two circular swings against each other, dying away together.
class Pendulums {
  const Pendulums({
    required this.first,
    required this.second,
    required this.share,
    required this.drift,
    required this.start,
  });

  /// Pairs that close into a figure with three to eight sides.
  static const _pairs = [
    (1, 2),
    (2, 3),
    (1, 3),
    (3, 4),
    (1, 4),
    (2, 5),
    (3, 5),
  ];

  factory Pendulums.of(DateTime day) {
    final date = day.toUtc();
    final random = math.Random(date.year * 10000 + date.month * 100 + date.day);
    final (first, second) = _pairs[random.nextInt(_pairs.length)];
    return Pendulums(
      first: first,
      second: second,
      share: .5 + .14 * random.nextDouble(),
      drift: .004 + .006 * random.nextDouble(),
      start: 2 * math.pi * random.nextDouble(),
    );
  }

  final int first, second;

  /// How much of the movement the first one has.
  final double share;

  /// They are never quite in step, so each round lies beside the last.
  final double drift;
  final double start;

  static const rounds = 34;
  static const steps = 150;

  /// Where the pen is after [turns] rounds, in a circle of radius one.
  Offset at(double turns) {
    final t = 2 * math.pi * turns;
    final swing = math.exp(-1.5 * turns / rounds);
    final a = first * t + start, b = second * (1 + drift) * t - start;
    return Offset(
          share * math.cos(a) + (1 - share) * math.cos(b),
          share * math.sin(a) - (1 - share) * math.sin(b),
        ) *
        swing;
  }
}

class _TailpiecePainter extends CustomPainter {
  _TailpiecePainter(this.swing, this.pen, this.ink) : super(repaint: pen);

  final Pendulums swing;
  final Animation<double> pen;
  final Color ink;

  /// Every round is its own stroke, so lines grow brighter where they cross.
  late List<Path> _paths;
  double? _drawnFor;

  Path _round(int round, double part, double radius) {
    final path = Path();
    final last = (Pendulums.steps * part).ceil();
    for (var i = 0; i <= last; i++) {
      final at = swing.at(round + math.min(i / Pendulums.steps, part)) * radius;
      i == 0 ? path.moveTo(at.dx, at.dy) : path.lineTo(at.dx, at.dy);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2;
    if (_drawnFor != radius) {
      _paths = [
        for (var i = 0; i < Pendulums.rounds; i++) _round(i, 1, radius),
      ];
      _drawnFor = radius;
    }
    final drawn = Curves.easeOutSine.transform(pen.value) * Pendulums.rounds;
    canvas.translate(size.width / 2, size.height / 2);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..strokeJoin = StrokeJoin.round
      ..color = ink.withValues(alpha: .42);
    // The pen comes down lightly, so the line has no blunt beginning.
    const touch = 24;
    for (var i = 0; i < touch; i++) {
      if (drawn * touch <= i) break;
      final from = swing.at(i / touch) * radius;
      final path = Path()..moveTo(from.dx, from.dy);
      for (var j = 1; j <= 8; j++) {
        final at = swing.at((i + j / 8) / touch) * radius;
        path.lineTo(at.dx, at.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .8
          ..color = ink.withValues(alpha: .42 * i / touch),
      );
    }
    final whole = drawn.floor();
    for (var i = 1; i < whole; i++) {
      canvas.drawPath(_paths[i], line);
    }
    if (whole > 0 && whole < Pendulums.rounds) {
      canvas.drawPath(_round(whole, drawn - whole, radius), line);
    }
  }

  @override
  bool shouldRepaint(_TailpiecePainter old) =>
      old.swing != swing || old.ink != ink;
}
