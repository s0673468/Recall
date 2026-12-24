import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';

/// The part of a page that was folded away behind it. It swings out from the
/// crease and falls flat; while it still stands at an angle the paper catches
/// the light and the words lie in its shade.
class Unfold extends StatelessWidget {
  const Unfold({
    super.key,
    required this.open,
    required this.child,
    this.sideways = false,
    this.before = 0,
    this.after = 0,
  });

  /// 0 folded away, 1 flat.
  final double open;
  final Widget child;

  /// The crease is the fold at the left instead of the line above.
  final bool sideways;

  /// Margins of the page around [child], which are paper too.
  final double before;
  final double after;

  @override
  Widget build(BuildContext context) {
    final angle = (1 - open.clamp(0.0, 1.0)) * 1.45;
    final up = math.sin(angle);
    final swing = Matrix4.identity()..setEntry(3, 2, .00042);
    sideways ? swing.rotateY(-angle) : swing.rotateX(angle);
    return Transform(
      transform: swing,
      alignment: sideways ? Alignment.topLeft : Alignment.topCenter,
      origin: sideways ? Offset(-before, 0) : null,
      child: CustomPaint(
        painter: _Paper(
          context.palette.liftDown.withValues(alpha: math.min(1, up * 1.2)),
          sideways: sideways,
          before: before,
          after: after,
          reach: MediaQuery.sizeOf(context).height * (sideways ? 1 : .6),
          above: sideways ? 80 : 0,
        ),
        child: Opacity(opacity: 1 - .75 * up, child: child),
      ),
    );
  }
}

class _Paper extends CustomPainter {
  const _Paper(
    this.color, {
    required this.before,
    required this.after,
    required this.reach,
    required this.above,
    required this.sideways,
  });

  final bool sideways;

  final Color color;
  final double before, after, reach, above;

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a == 0) return;
    final sheet = Rect.fromLTRB(
      -before,
      -above,
      size.width + after,
      math.max(size.height + 24, reach),
    );
    // It is darkest in the crease and brightest where it stands highest.
    canvas.drawRect(
      sheet,
      Paint()
        ..shader = LinearGradient(
          begin: sideways ? Alignment.centerLeft : Alignment.topCenter,
          end: sideways ? Alignment.centerRight : Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0), color],
          stops: const [0, .8],
        ).createShader(sheet),
    );
  }

  @override
  bool shouldRepaint(_Paper old) => old.color != color;
}
