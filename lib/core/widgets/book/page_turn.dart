import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';
import 'leaf.dart';

/// How a page gives way to the next one.
enum Turning {
  /// Read, and turned over to the left.
  on,

  /// Turned over to the right, among the pages still to come.
  again,

  /// The page turned last comes back from the left.
  undo,

  /// A loose sheet is laid over the page from the right.
  lay,

  /// That sheet is taken away again.
  lift,

  /// Nothing moves.
  still,
}

/// Turns from one page to the next. The new page is whole and live from the
/// first frame, so he can read and tap at once; what moves over it is only a
/// picture of paper.
class PageTurn extends StatefulWidget {
  const PageTurn({
    super.key,
    required this.pageKey,
    required this.child,
    this.turning = Turning.on,
    this.facing = false,
    this.wait = Duration.zero,
    this.next,
  });

  /// A new key turns the page. The same key only updates it.
  final Object pageKey;
  final Widget child;

  /// Optionally lay out one text page while the reader is still on this
  /// one. A misprediction is harmless. [pageKey] always decides what shows.
  final ({Object key, Widget child})? next;
  final Turning turning;

  /// Whether [child] is two pages side by side. The sheet then turns over the
  /// fold between them, with the next page on its back.
  final bool facing;

  /// How long the page lies there first, for a menu to get out of the way.
  final Duration wait;

  static const duration = Duration(milliseconds: 440);

  /// The thumb gets it moving, its own weight carries it, the air under it
  /// slows it down.
  static const curve = Cubic(.3, .16, .16, 1);

  @override
  State<PageTurn> createState() => _PageTurnState();
}

class _PageTurnState extends State<PageTurn>
    with SingleTickerProviderStateMixin {
  late final _motion =
      AnimationController(vsync: this, duration: PageTurn.duration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) setState(_clear);
        });
  final _paper = GlobalKey();
  _Pictures? _pictures;
  Object? _ready;
  Timer? _wait;
  // Give the answer time to unfold. If he is already moving on, do
  // nothing. No work is needed on page turns outside Study.
  void _prepare() {
    _wait?.cancel();
    _ready = null;
    final next = widget.next;
    if (next != null && next.key != widget.pageKey) {
      _wait = Timer(
        const Duration(milliseconds: 500),
        () => setState(() => _ready = next.key),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(PageTurn old) {
    super.didUpdateWidget(old);
    if (old.next?.key != widget.next?.key || old.pageKey != widget.pageKey) {
      _prepare();
    }
    if (old.pageKey == widget.pageKey) return;
    _clear();

    if (widget.turning == Turning.still || HouseMotion.isDisabled(context)) {
      return;
    }
    final before = _photograph();
    if (before == null) return;
    final pictures = _pictures = _Pictures(
      before: before,
      scale: _scale,
      turning: widget.turning,
      facing: widget.facing && old.facing,
      hold:
          widget.wait.inMicroseconds /
          (widget.wait + PageTurn.duration).inMicroseconds,
    );
    _motion.duration = widget.wait + PageTurn.duration;
    _motion.forward(from: 0);
    // A phone shows the new card live under the turning page. A picture
    // of it is only needed for an incoming sheet or the back of a spread.
    if (pictures.needsAfter) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && pictures == _pictures) pictures.after = _photograph();
      });
    }
  }

  double get _scale => math.min(MediaQuery.devicePixelRatioOf(context), 3);

  /// The page as it was last drawn, or null when it isn't on screen.
  ui.Image? _photograph() {
    final paper = _paper.currentContext?.findRenderObject();
    if (paper is! RenderRepaintBoundary ||
        !paper.hasSize ||
        paper.size.isEmpty) {
      return null;
    }
    try {
      return paper.toImageSync(pixelRatio: _scale);
    } catch (_) {
      // Never drawn, or about to be drawn again. The page changes without it.
      return null;
    }
  }

  void _clear() {
    _motion.stop();
    _pictures?.dispose();
    _pictures = null;
  }

  @override
  void dispose() {
    _clear();
    _wait?.cancel();
    _motion.dispose();
    super.dispose();
  }

  Widget _sheet(Object key, Widget child, {required bool waiting}) => Offstage(
    key: ValueKey(key),
    offstage: waiting,
    child: ExcludeFocus(
      excluding: waiting,
      child: TickerMode(enabled: !waiting, child: child),
    ),
  );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    // A sheet on its way over is nearer to the eye than the page, so it reaches
    // a little past it, over the name above and the key below.
    clipBehavior: Clip.none,
    children: [
      ClipRect(
        child: RepaintBoundary(
          key: _paper,
          child: ColoredBox(
            color: context.palette.page,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _sheet(widget.pageKey, widget.child, waiting: false),
                if (widget.next case final next? when next.key == _ready)
                  _sheet(next.key, next.child, waiting: true),
              ],
            ),
          ),
        ),
      ),
      if (_pictures case final pictures?)
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _TurnPainter(pictures, _motion)),
          ),
        ),
    ],
  );
}

class _Pictures {
  _Pictures({
    required this.before,
    required this.scale,
    required this.turning,
    required this.facing,
    required this.hold,
  });

  final ui.Image before;
  final double scale;
  final Turning turning;
  final bool facing;

  /// The part of the motion in which nothing moves yet.
  final double hold;
  late final Interval curve = Interval(hold, 1, curve: PageTurn.curve);

  /// There from the second frame on; until then nothing of it is in sight.
  ui.Image? after;

  bool get needsAfter =>
      turning == Turning.lay ||
      turning == Turning.undo ||
      (facing && turning != Turning.lift);

  // Both sides of the paper can use the same photograph in one frame.
  // Keep one shader per photograph until the whole turn is over. CanvasKit
  // releases its image handle when a shader is disposed, so give it its own.
  final _paints = <ui.Image, Paint>{};
  Paint picture(ui.Image image) => _paints.putIfAbsent(
    image,
    () => Paint()
      ..shader = ui.ImageShader(
        kIsWeb ? image.clone() : image,
        TileMode.clamp,
        TileMode.clamp,
        Matrix4.identity().storage,
        filterQuality: FilterQuality.medium,
      ),
  );

  void dispose() {
    for (final paint in _paints.values) {
      paint.shader?.dispose();
    }
    _paints.clear();
    before.dispose();
    after?.dispose();
    after = null;
  }
}

class _TurnPainter extends CustomPainter {
  _TurnPainter(this.pictures, this.motion) : super(repaint: motion);

  final _Pictures pictures;
  final Animation<double> motion;

  @override
  void paint(Canvas canvas, Size size) {
    final _Pictures(:before, :after, :scale, :turning, :facing) = pictures;
    final t = pictures.curve.transform(motion.value);
    final all = Offset.zero & size;
    void still(Rect part) => drawPart(canvas, before, part, part, scale);

    if (turning == Turning.lay || turning == Turning.lift) {
      final sheet = turning == Turning.lay ? after : before;
      canvas.clipRect(all);
      if (turning == Turning.lay) still(all);
      if (sheet == null) return;
      _slide(canvas, all, sheet, turning == Turning.lay ? 1 - t : t);
      return;
    }

    final half = size.width / 2;
    final left = Rect.fromLTWH(0, 0, half, size.height);
    final right = left.shift(Offset(half, 0));
    final undo = turning == Turning.undo;
    final toRight = turning == Turning.again;

    // What the sheet hasn't reached yet.
    if (facing) {
      still(toRight || undo ? right : left);
    } else if (undo) {
      still(all);
    }
    final front = undo ? after : before;
    final back = !facing
        ? null
        : undo
        ? before
        : after;
    if (front == null || (facing && back == null)) {
      // The first frame, before the new page has been drawn.
      if (facing) still(all);
      if (!facing && !undo) still(all);
      return;
    }
    Leaf(
      page: size,
      hinge: facing
          ? half
          : toRight
          ? size.width
          : 0,
      width: facing ? half : size.width,
      front: front,
      back: back,
      picture: pictures.picture,
      scale: scale,
      toRight: toRight,
    ).paint(canvas, undo ? 1 - t : t);
  }

  /// A loose sheet, [out] of place by a part of its width.
  void _slide(Canvas canvas, Rect all, ui.Image sheet, double out) {
    final x = all.width * out;
    const cast = 36.0;
    final shade = Rect.fromLTWH(x - cast, 0, cast, all.height);
    canvas.drawRect(
      shade,
      Paint()
        ..shader = ui.Gradient.linear(shade.centerRight, shade.centerLeft, [
          Color.fromRGBO(0, 0, 0, .5 * math.min(1, out * 6)),
          const Color(0x00000000),
        ]),
    );
    final to = all.translate(x, 0);
    drawPart(canvas, sheet, all, to, pictures.scale);
    // Off the page it catches a little light.
    canvas.drawRect(
      to,
      Paint()
        ..blendMode = BlendMode.plus
        ..color = Color.fromRGBO(255, 255, 255, .045 * math.min(1, out * 3)),
    );
  }

  @override
  bool shouldRepaint(_TurnPainter old) => old.pictures != pictures;
}
