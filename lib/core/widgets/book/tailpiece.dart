import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show
        DeviceGestureSettings,
        DragStartBehavior,
        PanGestureRecognizer,
        PointerDownEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';
import '../../platform/recall_platform.dart';

/// The drawing that closes a chapter. A pen hangs from two pendulums and draws
/// until they come to rest: one line, wide at first, then smaller and slower.
/// Every day has its own. He can take the pen, pull it anywhere and let go, and
/// it draws what that swing gives; the day's own is back the next time.
class Tailpiece extends StatefulWidget {
  const Tailpiece({super.key, required this.day, required this.size});

  final DateTime day;
  final double size;

  /// The next one draws itself again, for tests and the photo tool.
  static void resetForTest() => TailpieceState._seen = null;

  @override
  State<Tailpiece> createState() => TailpieceState();
}

@visibleForTesting
class TailpieceState extends State<Tailpiece>
    with SingleTickerProviderStateMixin {
  /// The day whose drawing he has already watched.
  static DateTime? _seen;

  late final _pen = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3400),
  );
  late Pendulums _swing = Pendulums.of(widget.day);

  /// What it draws now.
  Pendulums get swing => _swing;

  /// Where he holds the pen, from the middle, in a circle of radius one.
  final _held = ValueNotifier<Offset?>(null);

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
  void didUpdateWidget(Tailpiece oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.day != widget.day) _swing = Pendulums.of(widget.day);
  }

  @override
  void dispose() {
    _held.dispose();
    _pen.dispose();
    super.dispose();
  }

  bool _pageScrolls() {
    final page = context.findAncestorStateOfType<ScrollableState>()?.position;
    return page != null &&
        page.hasContentDimensions &&
        page.maxScrollExtent > page.minScrollExtent;
  }

  void _hold(Offset at) {
    final middle = Offset(widget.size / 2, widget.size / 2);
    final from = (at - middle) / (widget.size / 2);
    // The strings are only so long.
    _held.value = from.distance > 1 ? from / from.distance : from;
  }

  void _take(DragStartDetails details) {
    _pen.stop();
    _click();
    _hold(details.localPosition);
  }

  void _letGo(DragEndDetails details) {
    final from = _held.value;
    if (from == null) return;
    _held.value = null;
    _click();
    setState(() {
      _swing = Pendulums.of(
        widget.day,
      ).from(from, details.velocity.pixelsPerSecond / (widget.size / 2));
    });
    _draw();
  }

  /// The system took the finger away, so nothing was let go.
  void _drop() {
    if (_held.value == null) return;
    _held.value = null;
    _draw();
  }

  void _draw() {
    if (HouseMotion.isDisabled(context)) {
      _pen.value = 1;
    } else {
      _pen.forward(from: 0);
    }
  }

  void _click() {
    if (recallRunsAsNativeMobile()) unawaited(HapticFeedback.selectionClick());
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        _PenGrip: GestureRecognizerFactoryWithHandlers<_PenGrip>(
          () => _PenGrip(debugOwner: this),
          (grip) => grip
            ..scrolls = _pageScrolls
            // The pen is under the finger from where it touched.
            ..dragStartBehavior = DragStartBehavior.down
            ..onStart = _take
            ..onUpdate = ((details) => _hold(details.localPosition))
            ..onEnd = _letGo
            ..onCancel = _drop,
        ),
      },
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _TailpiecePainter(_swing, _pen, _held, context.palette.ink),
        ),
      ),
    ),
  );
}

/// Takes the pen before the page takes the finger, as long as the page has
/// nowhere to go. On a page that scrolls, a stroke up or down still scrolls it.
class _PenGrip extends PanGestureRecognizer {
  _PenGrip({super.debugOwner});

  bool Function() scrolls = _never;
  static bool _never() => false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    gestureSettings = scrolls()
        ? null
        : const DeviceGestureSettings(touchSlop: 2);
    super.addAllowedPointer(event);
  }
}

/// Two circular swings against each other, dying away together.
class Pendulums {
  const Pendulums({
    required this.first,
    required this.second,
    required this.share,
    required this.drift,
    required this.start,
    this.reach = 1,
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

  /// The same two pendulums let go at [at], with the push the hand gave them.
  /// Both hang together at the pen, so that point is where the line begins.
  Pendulums from(Offset at, Offset push) {
    // Only what goes round, not in or out, favours one of the two.
    final round = at.distance == 0
        ? 0.0
        : (at.dx * push.dy - at.dy * push.dx) / at.distance;
    return Pendulums(
      first: first,
      second: second,
      share: (share + round * .02).clamp(.3, .8),
      drift: drift,
      start: at.direction,
      reach: at.distance.clamp(.3, 1),
    );
  }

  final int first, second;

  /// How much of the movement the first one has.
  final double share;

  /// They are never quite in step, so each round lies beside the last.
  final double drift;

  /// The direction the pen starts from, and how far out.
  final double start;
  final double reach;

  static const rounds = 34;
  static const steps = 150;

  /// Where the pen is after [turns] rounds, in a circle of radius one.
  Offset at(double turns) {
    final t = 2 * math.pi * turns;
    final swing = reach * math.exp(-1.5 * turns / rounds);
    final a = first * t + start, b = second * (1 + drift) * t - start;
    return Offset(
          share * math.cos(a) + (1 - share) * math.cos(b),
          share * math.sin(a) - (1 - share) * math.sin(b),
        ) *
        swing;
  }
}

class _TailpiecePainter extends CustomPainter {
  _TailpiecePainter(this.swing, this.pen, this.held, this.ink)
    : super(repaint: Listenable.merge([pen, held]));

  final Pendulums swing;
  final Animation<double> pen;
  final ValueListenable<Offset?> held;
  final Color ink;

  /// Every round is its own stroke, so lines grow brighter where they cross.
  /// Each is worked out when the pen gets there.
  final _rounds = <Path>[];

  /// The pen comes down lightly, so the line has no blunt beginning.
  static const _touch = 24;
  final _first = <Path>[];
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

  Path _landing(int i, double radius) {
    final from = swing.at(i / _touch) * radius;
    final path = Path()..moveTo(from.dx, from.dy);
    for (var j = 1; j <= 8; j++) {
      final at = swing.at((i + j / 8) / _touch) * radius;
      path.lineTo(at.dx, at.dy);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2;
    if (_drawnFor != radius) {
      _rounds.clear();
      _first.clear();
      _drawnFor = radius;
    }
    canvas.translate(size.width / 2, size.height / 2);
    final held = this.held.value;
    // The last drawing steps back while he has the pen in his hand.
    final light = held == null ? .42 : .12;
    final drawn = Curves.easeOutSine.transform(pen.value) * Pendulums.rounds;
    Paint line(double alpha) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..strokeJoin = StrokeJoin.round
      ..color = ink.withValues(alpha: alpha);
    for (var i = 0; i < _touch && drawn * _touch > i; i++) {
      if (i == _first.length) _first.add(_landing(i, radius));
      canvas.drawPath(_first[i], line(light * i / _touch));
    }
    final whole = drawn.floor(), full = line(light);
    for (var i = 1; i < whole; i++) {
      while (i >= _rounds.length) {
        _rounds.add(_round(_rounds.length, 1, radius));
      }
      canvas.drawPath(_rounds[i], full);
    }
    if (whole > 0 && whole < Pendulums.rounds) {
      canvas.drawPath(_round(whole, drawn - whole, radius), full);
    }
    if (held != null) {
      canvas.drawCircle(held * radius, 4, Paint()..color = ink);
    }
  }

  @override
  bool shouldRepaint(_TailpiecePainter old) =>
      old.swing != swing || old.ink != ink;
}
