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

    const across = _columns + 1;
    const count = across * (_rows + 1);
    final at = Float32List(count * 2);
    final frontTexture = Float32List(count * 2);
    final backTexture = facing ? Float32List(count * 2) : null;
    final frontShade = Int32List(count);
    final backShade = Int32List(count);
    final frontLight = Int32List(count);
    final lean = Float32List(count);

    // Along every row: the farthest the sheet reaches, and its free edge.
    final reach = Float32List(_rows + 1), reachUp = Float32List(_rows + 1);
    final free = Float32List(_rows + 1), freeUp = Float32List(_rows + 1);
    final reachAt = Float32List(_rows + 1), freeAt = Float32List(_rows + 1);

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
        final i = row * across + column;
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
    const capacity = _columns * _rows * 6;
    final frontIndices = Uint16List(capacity);
    final backIndices = Uint16List(capacity);
    var frontEnd = 0, backEnd = 0;
    for (var column = 0; column < _columns; column++) {
      for (var row = 0; row < _rows; row++) {
        final a = row * across + column;
        final b = a + 1, c = a + across, d = c + 1;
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

    final plain = Paint()..color = const Color(0xFFFFFFFF);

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
    sheet(
      fronts,
      frontLight,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..blendMode = BlendMode.plus,
    );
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
      sheet(
        backs,
        frontLight,
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..blendMode = BlendMode.plus,
      );
    } else {
      sheet(backs, backShade, plain);
      // Print shows through thin paper, the wrong way round.
      final faint = Int32List(count)
        ..fillRange(0, count, const Color(0x0DFFFFFF).toARGB32());
      sheet(backs, faint, picture(front), frontTexture);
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
    final at = <double>[];
    final colors = <int>[];
    final indices = <int>[];
    final side = away ? 1 : -1;
    for (var row = 0; row <= _rows; row++) {
      final a = colors.length;
      at.addAll([x[row], y[row], x[row] + soft(row) * side, y[row]]);
      colors.addAll([deep(row), 0]);
      if (row < _rows) indices.addAll([a, a + 1, a + 2, a + 1, a + 3, a + 2]);
    }
    const steps = 10;
    for (final row in const [0, _rows]) {
      final corner = colors.length;
      at.addAll([x[row], y[row]]);
      colors.add(deep(row));
      for (var step = 0; step <= steps; step++) {
        final turn = math.pi * step / steps;
        final out = soft(row) * (1 - .3 * math.sin(turn));
        at.addAll([
          x[row] + math.cos(turn) * out * side,
          y[row] + math.sin(turn) * out * (row == 0 ? -1 : 1),
        ]);
        colors.add(0);
        if (step > 0) {
          indices.addAll([corner, corner + step, corner + step + 1]);
        }
      }
    }
    final vertices = ui.Vertices.raw(
      VertexMode.triangles,
      Float32List.fromList(at),
      colors: Int32List.fromList(colors),
      indices: Uint16List.fromList(indices),
    );
    canvas.drawVertices(
      vertices,
      BlendMode.modulate,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    vertices.dispose();
  }
}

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
  Paint()..filterQuality = FilterQuality.medium,
);
