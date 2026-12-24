import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';

/// The corner of a page folded down, the way anyone marks one to come back to.
/// It folds the moment [folded] turns true and stays with the page.
class DogEar extends StatefulWidget {
  const DogEar({super.key, required this.folded, required this.child});

  final bool folded;
  final Widget child;

  /// How far along each edge the fold starts.
  static const size = 46.0;

  @override
  State<DogEar> createState() => _DogEarState();
}

class _DogEarState extends State<DogEar> with SingleTickerProviderStateMixin {
  /// The menu he flagged it from has to be out of the way first.
  static const _wait = Duration(milliseconds: 260);

  late final _fold = AnimationController(
    vsync: this,
    duration: _wait + const Duration(milliseconds: 460),
    reverseDuration: const Duration(milliseconds: 300),
    value: widget.folded ? 1 : 0,
  );

  /// A finger takes the corner over and presses it flat.
  late final _pressed = CurvedAnimation(
    parent: _fold,
    curve: Interval(
      _wait.inMilliseconds / (_wait.inMilliseconds + 460),
      1,
      curve: const Cubic(.45, .05, .2, 1),
    ),
    reverseCurve: Curves.easeInOut,
  );

  @override
  void didUpdateWidget(DogEar old) {
    super.didUpdateWidget(old);
    if (old.folded == widget.folded) return;
    if (HouseMotion.isDisabled(context)) {
      _fold.value = widget.folded ? 1 : 0;
    } else if (widget.folded) {
      _fold.forward(from: 0);
    } else {
      _fold.reverse();
    }
  }

  @override
  void dispose() {
    _pressed.dispose();
    _fold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _EarPainter(_pressed, context.palette.page),
    child: widget.child,
  );
}

class _EarPainter extends CustomPainter {
  _EarPainter(this.fold, this.page) : super(repaint: fold);

  final Animation<double> fold;
  final Color page;

  static const _back = Color(0xFF212426);
  static const _tip = Color(0xFF282C2E);
  static const _lit = Color(0xFF4A4F51);

  @override
  void paint(Canvas canvas, Size size) {
    if (fold.value == 0) return;
    final angle = math.pi * fold.value;
    const side = DogEar.size;
    final corner = Offset(size.width, 0);
    final a = corner + const Offset(-side, 0);
    final b = corner + const Offset(0, side);
    final middle = Offset.lerp(a, b, .5)!;
    final up = math.sin(angle);
    // The tip swings over the crease, nearer to the eye while it stands.
    final tip = middle + (corner - middle) * math.cos(angle) * (1 + .12 * up);

    // Where the corner was, the pages underneath, in the shade.
    canvas.drawPath(
      Path()..addPolygon([a, corner, b], true),
      Paint()..color = Color.lerp(page, const Color(0xFF000000), .45)!,
    );
    if (angle > math.pi / 2) {
      // Its own shadow on the page, wide while it stands and tight when flat.
      final flat = (angle / math.pi - .5) * 2;
      final reach = tip + const Offset(-1.5, 2.5) * (1 + 3 * up);
      canvas.drawPath(
        Path()..addPolygon([a, reach, b], true),
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, .55 * flat)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2 + 5 * up),
      );
    }
    // Paper has no needle points: the tip is a little worn.
    final flap = Path()
      ..moveTo(a.dx, a.dy)
      ..lineTo(tip.dx + (a.dx - tip.dx) * .1, tip.dy + (a.dy - tip.dy) * .1)
      ..quadraticBezierTo(
        tip.dx,
        tip.dy,
        tip.dx + (b.dx - tip.dx) * .1,
        tip.dy + (b.dy - tip.dy) * .1,
      )
      ..lineTo(b.dx, b.dy)
      ..close();
    canvas.drawPath(
      flap,
      Paint()
        ..shader = LinearGradient(
          // Rounded over the crease, where it catches the light.
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: angle > math.pi / 2
              ? [_lit, _back, _tip]
              : [Color.lerp(page, _lit, up)!, page, page],
          stops: const [.5, .62, 1],
        ).createShader(Rect.fromLTWH(a.dx, a.dy, side, side)),
    );
  }

  @override
  bool shouldRepaint(_EarPainter old) => old.page != page;
}
