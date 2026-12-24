import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

/// A page opened over another one is a sheet laid on it from the right, and
/// going back takes it away again. The page below never moves or shows through;
/// it only lies in the sheet's shade. On Android the sheet follows the thumb
/// that pulls it back.
class PaperPageTransitionsBuilder extends PageTransitionsBuilder {
  const PaperPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 420);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 320);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _LaidSheet(route: route, animation: animation, child: child);
}

class _LaidSheet extends StatefulWidget {
  const _LaidSheet({
    required this.route,
    required this.animation,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
  final Widget child;

  @override
  State<_LaidSheet> createState() => _LaidSheetState();
}

class _LaidSheetState extends State<_LaidSheet> with WidgetsBindingObserver {
  /// How far the sheet is out of place, from 0 to 1, while the thumb has it and
  /// after it let go; null when no thumb was involved.
  double? _pulled;
  bool _leaving = false, _released = false;

  /// The thumb moves less than the sheet has to go, so it leads by a part.
  static const _follow = .42;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.animation.addStatusListener(_settled);
  }

  @override
  void didUpdateWidget(_LaidSheet old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    old.animation.removeStatusListener(_settled);
    widget.animation.addStatusListener(_settled);
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_settled);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _settled(AnimationStatus status) {
    // The route jumps back to its end before it runs out; that's not arriving.
    if (_leaving || _pulled == null || !mounted) return;
    if (status == AnimationStatus.completed) {
      setState(() => _pulled = null);
    }
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    final route = widget.route;
    if (event.isButtonEvent || !route.isCurrent || !route.popGestureEnabled) {
      return false;
    }
    route.handleStartBackGesture(progress: 1 - event.progress);
    setState(() {
      _leaving = _released = false;
      _pulled = event.progress * _follow;
    });
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) {
    widget.route.handleUpdateBackGestureProgress(progress: 1 - event.progress);
    setState(() => _pulled = event.progress * _follow);
  }

  /// Where the route stood when he let go, so the sheet goes on from there.
  double _from = 1;

  @override
  void handleCancelBackGesture() {
    _from = widget.animation.value;
    widget.route.handleCancelBackGesture();
    if (mounted) setState(() => _released = true);
  }

  @override
  void handleCommitBackGesture() {
    // The route starts its way out from the very beginning.
    _from = 1;
    setState(() {
      _leaving = true;
      _released = true;
    });
    widget.route.handleCommitBackGesture();
  }

  double _out() {
    final at = widget.animation.value;
    final pulled = _pulled;
    if (pulled == null) {
      return widget.animation.status == AnimationStatus.reverse
          // Starts fast, like everything that leaves under a thumb.
          ? HouseMotion.standard.transform(1 - at)
          : 1 - HouseMotion.standard.transform(at);
    }
    if (!_released) return pulled;
    if (_leaving) {
      return pulled + (1 - pulled) * HouseMotion.standard.transform(1 - at);
    }
    final back = _from >= 1 ? 1.0 : ((at - _from) / (1 - _from)).clamp(0, 1);
    return pulled * (1 - HouseMotion.standard.transform(back.toDouble()));
  }

  @override
  Widget build(BuildContext context) {
    final still = HouseMotion.isDisabled(context);
    return AnimatedBuilder(
      animation: widget.animation,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final out = still ? (widget.animation.value == 0 ? 1.0 : 0.0) : _out();
        return CustomPaint(
          painter: _Shade(out),
          foregroundPainter: _Light(out),
          child: FractionalTranslation(
            translation: Offset(out, 0),
            child: child,
          ),
        );
      },
    );
  }
}

/// What the sheet casts on the page below: a wide soft shade all over, and a
/// deeper one along its edge.
class _Shade extends CustomPainter {
  const _Shade(this.out);
  final double out;

  static const _cast = 44.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (out <= 0 || out >= 1) return;
    final x = size.width * out;
    canvas.drawRect(
      Rect.fromLTRB(0, 0, x, size.height),
      Paint()..color = Color.fromRGBO(0, 0, 0, .42 * (1 - out)),
    );
    final edge = Rect.fromLTRB(x - _cast, 0, x, size.height);
    canvas
      ..clipRect(Offset.zero & size)
      ..drawRect(
        edge,
        Paint()
          ..shader = LinearGradient(
            colors: [
              const Color(0x00000000),
              Color.fromRGBO(0, 0, 0, .55 * (out * 8).clamp(0, 1)),
            ],
          ).createShader(edge),
      );
  }

  @override
  bool shouldRepaint(_Shade old) => old.out != out;
}

/// The light its raised edge catches, gone once it lies flat.
class _Light extends CustomPainter {
  const _Light(this.out);
  final double out;

  @override
  void paint(Canvas canvas, Size size) {
    if (out <= 0 || out >= 1) return;
    final x = size.width * out;
    final up = (out * 5).clamp(0.0, 1.0);
    final near = Rect.fromLTWH(x, 0, 90, size.height);
    canvas
      ..drawRect(
        near,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = LinearGradient(
            colors: [
              Color.fromRGBO(255, 255, 255, .07 * up),
              const Color(0x00FFFFFF),
            ],
          ).createShader(near),
      )
      ..drawRect(
        Rect.fromLTWH(x, 0, 1, size.height),
        Paint()..color = Color.fromRGBO(255, 255, 255, .1 * up),
      );
  }

  @override
  bool shouldRepaint(_Light old) => old.out != out;
}
