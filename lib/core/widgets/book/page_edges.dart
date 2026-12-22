import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';

/// A few soft page edges on both sides of an open spread. They move from the
/// right to the left as the session goes, which is how a book tells you how
/// far along you are: you feel it, you never read it. A single page on a phone
/// has no room for them beside its text, so it goes without.
class PageEdges extends StatelessWidget {
  const PageEdges({super.key, required this.done, required this.left});

  /// Cards behind and still ahead in this session, the open one included.
  final int done;
  final int left;

  static const sheets = 5;

  @override
  Widget build(BuildContext context) {
    final total = done + left;
    final count = total < sheets ? total : sheets;
    final read = total == 0 ? 0.0 : count * done / total;
    return ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: read),
        duration: HouseMotion.duration(
          context,
          const Duration(milliseconds: 260),
        ),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) => CustomPaint(
          painter: _EdgePainter(
            read: value,
            count: count,
            color: context.palette.faint,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _EdgePainter extends CustomPainter {
  const _EdgePainter({
    required this.read,
    required this.count,
    required this.color,
  });

  final double read;
  final int count;
  final Color color;

  static const _step = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    void side(double sheets, bool right) {
      for (var i = 0; i < sheets.ceil(); i++) {
        final part = (sheets - i).clamp(0.0, 1.0);
        // The outermost sheet sits lowest, like a block of pages fanned open.
        final fromEdge = 3 + _step * i;
        final x = right ? size.width - fromEdge : fromEdge;
        final drop = 7.0 * (sheets - i);
        canvas.drawLine(
          Offset(x, drop),
          Offset(x, size.height),
          Paint()
            ..color = color.withValues(alpha: color.a * .6 * part)
            ..strokeWidth = .8,
        );
      }
    }

    side(read, false);
    side(count - read, true);
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.read != read || old.count != count || old.color != color;
}
