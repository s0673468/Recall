import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

/// One sheet of paper on its way over, bent the way paper bends: the edge under
/// the thumb goes first and the rest follows it round. It is worked out in
/// space, column by column, then lit from the upper left and seen from above.
///
/// [turned] is 0 while the sheet lies where it was read and 1 once it lies on
/// the other side of the [hinge].
class Leaf {
  const Leaf({
    required this.page,
    required this.hinge,
    required this.width,
    required this.front,
    required this.picture,
    required this.scale,
    this.back,
    this.toRight = false,
  });

  /// The whole area the sheet moves in.
  final Size page;

  /// Where it is held, and how far it reaches from there.
  final double hinge;
  final double width;

  /// Pictures of whole pages; the sheet shows its own part of them.
  final ui.Image front;
  final ui.Image? back;
  final Paint Function(ui.Image) picture;

  /// Pixels in the pictures for each point on the page.
  final double scale;

  /// Turns over to the right, back among the pages still to come.
  final bool toRight;

  static const _columns = 44;
  static const _rows = 9;
  static const _across = _columns + 1;
  static const _count = _across * (_rows + 1);
  static const _capacity = _columns * _rows * 6;
  static const _shadowSteps = 10;
  static const _shadowVerts = (_rows + 1) * 2 + 2 * (_shadowSteps + 2);
  static const _shadowIndexCount = _rows * 6 + 2 * _shadowSteps * 3;

  // Scratch buffers reused across animation frames (paint runs synchronously on the UI isolate).
  static final _at = Float32List(_count * 2);
  static final _frontTexture = Float32List(_count * 2);
  static final _backTexture = Float32List(_count * 2);
  static final _frontShade = Int32List(_count);
  static final _backShade = Int32List(_count);
  static final _frontLight = Int32List(_count);
  static final _lean = Float32List(_count);
  static final _faint = Int32List(_count)
    ..fillRange(0, _count, const Color(0x0DFFFFFF).toARGB32());
  static final _reach = Float32List(_rows + 1);
  static final _reachUp = Float32List(_rows + 1);
  static final _reachAt = Float32List(_rows + 1);
  static final _free = Float32List(_rows + 1);
  static final _freeUp = Float32List(_rows + 1);
  static final _freeAt = Float32List(_rows + 1);
  static final _frontIndices = Uint16List(_capacity);
  static final _backIndices = Uint16List(_capacity);
  static final _shadowAt = Float32List(_shadowVerts * 2);
  static final _shadowColors = Int32List(_shadowVerts);
  static final _shadowIndices = Uint16List(_shadowIndexCount);
  static final _plainPaint = Paint()..color = const Color(0xFFFFFFFF);
  static final _plusPaint = Paint()
    ..color = const Color(0xFFFFFFFF)
    ..blendMode = BlendMode.plus;

  /// The empty side in shade (#1b1d1f) and in full light (#34383a).
  /// Work in the vertex buffer's colour space, without a Color per point.
  static int _paper(double light) {
    final red = 27 + (25 * light).round();
    final green = 29 + (27 * light).round();
    return 0xFF000000 | red << 16 | green << 8 | (green + 2);
  }

  void paint(Canvas canvas, double turned) {
    if (turned <= 0 && back == null) {
      _flat(canvas);
      return;
    }
    final facing = back != null;
    // A page with another one behind the fold is stiffer than a loose one.
    final bend = facing ? .95 : .6;
    final eye = 2.3 * math.max(page.width, page.height);
    final sway = .32 * turned * (1 - turned);

    final at = _at;
    final frontTexture = _frontTexture;
    final backTexture = facing ? _backTexture : null;
    final frontShade = _frontShade;
    final backShade = _backShade;
    final frontLight = _frontLight;
    final lean = _lean;

    // Along every row: the farthest the sheet reaches, and its free edge.
    final reach = _reach, reachUp = _reachUp;
    final free = _free, freeUp = _freeUp;
    final reachAt = _reachAt, freeAt = _freeAt;

    for (var row = 0; row <= _rows; row++) {
      final v = row / _rows;
      final y = v * page.height;
      // The thumb is at the foot, so the foot leads a little.
      final p = (turned + sway * (v - .5)).clamp(0.0, 1.0);
      double angle(double u) {
        final t = ((u - 1 + p * (1 + bend)) / bend).clamp(0.0, 1.0);
        return math.pi * t * t * (3 - 2 * t);
      }

      const step = 1 / _columns;
      var x = 0.0, z = 0.0, far = double.negativeInfinity;
      for (var column = 0; column <= _columns; column++) {
        final u = column * step;
        if (column > 0) {
          final a = angle(u - step / 2);
          x += math.cos(a) * width * step;
          z += math.sin(a) * width * step;
        }
        final a = angle(u);
        final i = row * _across + column;
        final near = eye / (eye - z);
        final onPage = hinge + (toRight ? -x : x);
        final px = page.width / 2 + (onPage - page.width / 2) * near;
        final py = page.height * .45 + (y - page.height * .45) * near;
        at[i * 2] = px;
        at[i * 2 + 1] = py;
        lean[i] = a;

        final from = u * width;
        frontTexture[i * 2] = (hinge + (toRight ? -from : from)) * scale;
        frontTexture[i * 2 + 1] = y * scale;
        if (backTexture != null) {
          backTexture[i * 2] = (hinge + (toRight ? from : -from)) * scale;
          backTexture[i * 2 + 1] = y * scale;
        }

        final up = math.sin(a).clamp(0.0, 1.0);
        frontShade[i] = _grey(1 - .3 * up * up * up);
        backShade[i] = facing ? _grey(1 - .22 * up) : _paper(up);
        frontLight[i] = _grey(.105 * math.pow(up, 1.4).toDouble());

        final outward = toRight ? -px : px;
        if (outward > far) {
          far = outward;
          reach[row] = px;
          reachUp[row] = z;
          reachAt[row] = py;
        }
        if (column == _columns) {
          free[row] = px;
          freeUp[row] = z;
          freeAt[row] = py;
        }
      }
    }

    // Each patch contributes two triangles to exactly one side. Fill the
    // two buffers directly; they are shared by the ink and light passes.
    final frontIndices = _frontIndices;
    final backIndices = _backIndices;
    var frontEnd = 0, backEnd = 0;
    for (var column = 0; column < _columns; column++) {
      for (var row = 0; row < _rows; row++) {
        final a = row * _across + column;
        final b = a + 1, c = a + _across, d = c + 1;
        final over = (lean[a] + lean[b] + lean[c] + lean[d]) / 4 > math.pi / 2;
        final indices = over ? backIndices : frontIndices;
        final i = over ? backEnd : frontEnd;
        indices[i] = a;
        indices[i + 1] = b;
        indices[i + 2] = c;
        indices[i + 3] = b;
        indices[i + 4] = d;
        indices[i + 5] = c;
        if (over) {
          backEnd += 6;
        } else {
          frontEnd += 6;
        }
      }
    }
    final fronts = Uint16List.sublistView(frontIndices, 0, frontEnd);
    final backs = Uint16List.sublistView(backIndices, 0, backEnd);

    void sheet(
      Uint16List which,
      Int32List colors,
      Paint paint, [
      Float32List? of,
    ]) {
      if (which.isEmpty) return;
      final vertices = ui.Vertices.raw(
        VertexMode.triangles,
        at,
        textureCoordinates: of,
        colors: colors,
        indices: which,
      );
      canvas.drawVertices(vertices, BlendMode.modulate, paint);
      vertices.dispose();
    }

    // On the page it uncovers.
    _shadow(
      canvas,
      reach,
      reachAt,
      reachUp,
      away: !toRight,
      strength: .62,
      spread: .55,
    );
    sheet(fronts, frontShade, picture(front), frontTexture);
    sheet(fronts, frontLight, _plusPaint);
    // On the part of itself, or the page, that it is about to cover.
    _shadow(
      canvas,
      free,
      freeAt,
      freeUp,
      away: toRight,
      strength: .5,
      spread: .45,
    );
    if (back case final back?) {
      sheet(backs, backShade, picture(back), backTexture);
      sheet(backs, frontLight, _plusPaint);
    } else {
      sheet(backs, backShade, _plainPaint);
      // Print shows through thin paper, the wrong way round.
      sheet(backs, _faint, picture(front), frontTexture);
    }
  }

  static int _grey(double value) {
    final v = (value * 255).round().clamp(0, 255);
    return 0xFF000000 | v << 16 | v << 8 | v;
  }

  void _flat(Canvas canvas) {
    final area = Rect.fromLTWH(
      toRight ? hinge - width : hinge,
      0,
      width,
      page.height,
    );
    drawPart(canvas, front, area, area, scale);
  }

  /// Shade that falls from a raised edge, softer and wider the higher it is. It
  /// goes round both corners of the sheet instead of stopping there.
  void _shadow(
    Canvas canvas,
    Float32List x,
    Float32List y,
    Float32List up, {
    required bool away,
    required double strength,
    required double spread,
  }) {
    double soft(int row) => 10 + up[row] * spread;
    int deep(int row) =>
        (strength * (up[row] / 36).clamp(0.0, 1.0) * 255).round() << 24;
    final at = _shadowAt;
    final colors = _shadowColors;
    final indices = _shadowIndices;
    var vi = 0;
    var ii = 0;
    final side = away ? 1 : -1;
    for (var row = 0; row <= _rows; row++) {
      final a = vi;
      final xr = x[row], yr = y[row];
      at[vi * 2] = xr;
      at[vi * 2 + 1] = yr;
      colors[vi++] = deep(row);
      at[vi * 2] = xr + soft(row) * side;
      at[vi * 2 + 1] = yr;
      colors[vi++] = 0;
      if (row < _rows) {
        indices[ii++] = a;
        indices[ii++] = a + 1;
        indices[ii++] = a + 2;
        indices[ii++] = a + 1;
        indices[ii++] = a + 3;
        indices[ii++] = a + 2;
      }
    }
    for (final row in const [0, _rows]) {
      final corner = vi;
      final xr = x[row], yr = y[row];
      final ySign = row == 0 ? -1 : 1;
      final sRow = soft(row);
      at[vi * 2] = xr;
      at[vi * 2 + 1] = yr;
      colors[vi++] = deep(row);
      for (var step = 0; step <= _shadowSteps; step++) {
        final turn = math.pi * step / _shadowSteps;
        final out = sRow * (1 - .3 * math.sin(turn));
        at[vi * 2] = xr + math.cos(turn) * out * side;
        at[vi * 2 + 1] = yr + math.sin(turn) * out * ySign;
        colors[vi++] = 0;
        if (step > 0) {
          indices[ii++] = corner;
          indices[ii++] = corner + step;
          indices[ii++] = corner + step + 1;
        }
      }
    }
    final vertices = ui.Vertices.raw(
      VertexMode.triangles,
      at,
      colors: colors,
      indices: indices,
    );
    canvas.drawVertices(vertices, BlendMode.modulate, _plainPaint);
    vertices.dispose();
  }
}

final _drawPartPaint = Paint()..filterQuality = FilterQuality.medium;

/// Draws [from] a picture of a page [to] a place on it.
void drawPart(
  Canvas canvas,
  ui.Image image,
  Rect from,
  Rect to,
  double scale,
) => canvas.drawImageRect(
  image,
  Rect.fromLTRB(
    from.left * scale,
    from.top * scale,
    from.right * scale,
    from.bottom * scale,
  ),
  to,
  _drawPartPaint,
);
