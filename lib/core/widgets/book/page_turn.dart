import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';

/// Turns from one page to the next. The new page is complete underneath from
/// the first frame, so nothing flickers or fades; the old one lifts away over
/// it. A page that will come back later slides back to the right instead.
class PageTurn extends StatefulWidget {
  const PageTurn({
    super.key,
    required this.pageKey,
    required this.child,
    this.putBack = false,
    this.background,
  });

  /// A new key turns the page. The same key only updates it.
  final Object pageKey;
  final Widget child;

  /// Whether the page being left goes back into the pages still to come.
  final bool putBack;
  final Color? background;

  @override
  State<PageTurn> createState() => _PageTurnState();
}

class _PageTurnState extends State<PageTurn>
    with SingleTickerProviderStateMixin {
  static const _turn = Duration(milliseconds: 260);
  late final _motion =
      AnimationController(vsync: this, duration: _turn, value: 1)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed && _leaving != null) {
            setState(() => _leaving = null);
          }
        });
  // Each page keeps its own state, scroll position included, as it leaves.
  GlobalKey _page = GlobalKey();
  ({GlobalKey key, Widget child, Color? background})? _leaving;
  bool _putBack = false;

  @override
  void didUpdateWidget(PageTurn old) {
    super.didUpdateWidget(old);
    if (old.pageKey == widget.pageKey) return;
    final before = _page;
    _page = GlobalKey();
    if (HouseMotion.isDisabled(context)) {
      _leaving = null;
      _motion.value = 1;
      return;
    }
    _leaving = (key: before, child: old.child, background: old.background);
    _putBack = widget.putBack;
    _motion.forward(from: 0);
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  Widget _sheet(GlobalKey key, Widget child, Color? background, bool live) =>
      IgnorePointer(
        key: key,
        ignoring: !live,
        child: ExcludeFocus(
          excluding: !live,
          child: ExcludeSemantics(
            excluding: !live,
            child: ColoredBox(
              color: background ?? context.palette.page,
              child: child,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final leaving = _leaving;
    return AnimatedBuilder(
      animation: _motion,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_motion.value);
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              _sheet(_page, widget.child, widget.background, true),
              if (leaving != null)
                _LiftedPage(
                  progress: t,
                  putBack: _putBack,
                  shade: context.palette.brightness == Brightness.light
                      ? .10
                      : .45,
                  child: _sheet(
                    leaving.key,
                    leaving.child,
                    leaving.background,
                    false,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _LiftedPage extends StatelessWidget {
  const _LiftedPage({
    required this.progress,
    required this.putBack,
    required this.shade,
    required this.child,
  });

  final double progress;
  final bool putBack;
  final double shade;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final edge = width * (putBack ? progress : 1 - progress);
      const cast = 28.0;
      return Stack(
        fit: StackFit.expand,
        children: [
          // The edge of the lifted page throws a short shadow on the next one.
          Positioned(
            top: 0,
            bottom: 0,
            left: putBack ? edge - cast : edge,
            width: cast,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: putBack ? Alignment.centerRight : Alignment.centerLeft,
                  end: putBack ? Alignment.centerLeft : Alignment.centerRight,
                  colors: [
                    Colors.black.withValues(alpha: shade * (1 - progress)),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          if (putBack)
            Transform.translate(offset: Offset(edge, 0), child: child)
          else
            ClipRect(
              clipper: _Before(edge),
              child: Transform.translate(
                offset: Offset(-width * .12 * progress, 0),
                child: child,
              ),
            ),
        ],
      );
    },
  );
}

class _Before extends CustomClipper<Rect> {
  const _Before(this.x);
  final double x;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, x, size.height);

  @override
  bool shouldReclip(_Before old) => old.x != x;
}
