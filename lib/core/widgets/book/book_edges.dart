import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';

/// Lines soften as they leave the page instead of being cut: always at the
/// foot when something lies below it, and at the head once the page has moved.
class BookEdges extends StatefulWidget {
  const BookEdges({super.key, required this.child, this.foot = false});

  final Widget child;

  /// Whether a button or the bar of words lies right under the page.
  final bool foot;

  @override
  State<BookEdges> createState() => _BookEdgesState();
}

class _BookEdgesState extends State<BookEdges> {
  static const _head = 16.0;
  static const _foot = 24.0;

  final _moved = ValueNotifier<double>(0);

  bool _follow(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    final moved = (metrics.pixels / _head).clamp(0.0, 1.0);
    if (moved == _moved.value) return false;
    // A first layout reports its size while the frame is still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _moved.value = moved;
    });
    return false;
  }

  @override
  void dispose() {
    _moved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = context.palette.page;
    Widget edge(double strength, Alignment from, Alignment to) => IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: from,
            end: to,
            colors: [
              page.withValues(alpha: strength),
              page.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => n.depth == 0 && _follow(n.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => n.depth == 0 && _follow(n.metrics),
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: _head,
              child: ValueListenableBuilder(
                valueListenable: _moved,
                builder: (context, moved, _) => moved == 0
                    ? const SizedBox.shrink()
                    : edge(moved, Alignment.topCenter, Alignment.bottomCenter),
              ),
            ),
            if (widget.foot)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: _foot,
                child: edge(1, Alignment.bottomCenter, Alignment.topCenter),
              ),
          ],
        ),
      ),
    );
  }
}
