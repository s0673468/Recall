import 'dart:math' as math;

/// Takes the empty bands above and below a figure's drawing off its canvas, so
/// the picture sits as close to its title as it looks. The drawing itself is
/// never touched. Anything this can't measure for certain leaves the figure
/// exactly as it came.
String tightFigure(String svg) {
  final canvas = _canvas.firstMatch(svg);
  if (canvas == null) return svg;
  final box = _numbers(canvas[1]!);
  if (box.length != 4 || box[2] <= 0 || box[3] <= 0) return svg;
  final [left, top, width, height] = box;
  final ink = _inkRows(svg);
  if (ink == null) return svg;
  final from = math.max(top, ink.$1 - _air);
  final to = math.min(top + height, ink.$2 + _air);
  // A sliver isn't a drawing, and a small trim isn't worth a different shape.
  if (to - from < height / 4 || height - (to - from) < height / 20) return svg;
  String plain(double v) =>
      v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
  return svg.replaceRange(
    canvas.start,
    canvas.end,
    'viewBox="${plain(left)} ${plain(from)} ${plain(width)} '
    '${plain(to - from)}"',
  );
}

const _air = 8.0;
final _canvas = RegExp(r"""viewBox\s*=\s*["']([^"']*)["']""");
final _tag = RegExp(r'<(/?)([a-zA-Z]+)((?:[^>"]|"[^"]*")*)>');
final _attribute = RegExp(r'([\w-]+)\s*=\s*"([^"]*)"');
final _number = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');
final _pen = RegExp(r'([A-Za-z])([^A-Za-z]*)');

/// How many numbers each absolute path step takes and which are heights.
/// Relative steps and arcs would need the pen's place, so they are not here.
const _steps = {
  'M': (2, [1]),
  'L': (2, [1]),
  'T': (2, [1]),
  'S': (4, [1, 3]),
  'Q': (4, [1, 3]),
  'C': (6, [1, 3, 5]),
  'V': (1, [0]),
  'H': (1, <int>[]),
  'Z': (0, <int>[]),
  'z': (0, <int>[]),
};

List<double> _numbers(String text) => [
  for (final match in _number.allMatches(text)) double.parse(match[0]!),
];

/// The first and last height anything is drawn at, or null when unsure.
(double, double)? _inkRows(String svg) {
  if (svg.contains('<!')) return null;
  var first = double.infinity, last = double.negativeInfinity;
  void reach(double from, double to) {
    first = math.min(first, math.min(from, to));
    last = math.max(last, math.max(from, to));
  }

  // Letter size and line width carry over to whatever sits inside.
  final open = [(size: 16.0, line: 1.0)];
  var baseline = 0.0;
  for (final tag in _tag.allMatches(svg)) {
    if (tag[1] == '/') {
      if (open.length == 1) return null;
      open.removeLast();
      continue;
    }
    final at = {
      for (final match in _attribute.allMatches(tag[3]!)) match[1]!: match[2]!,
    };
    if (const [
      'transform',
      'style',
      'class',
      'clip-path',
      'mask',
    ].any(at.containsKey)) {
      return null;
    }
    // NaN for a percentage or a unit, which ends in "unsure" below.
    double number(String key, double otherwise) => at[key] == null
        ? otherwise
        : double.tryParse(at[key]!.trim()) ?? double.nan;
    final size = number('font-size', open.last.size);
    final line = number('stroke-width', open.last.line);
    if (!tag[3]!.trimRight().endsWith('/')) open.add((size: size, line: line));
    switch (tag[2]!) {
      case 'svg' || 'g' || 'title' || 'desc':
        break;
      case 'rect':
        final y = number('y', 0);
        reach(y - line / 2, y + number('height', double.nan) + line / 2);
      case 'circle':
        final y = number('cy', 0), r = number('r', double.nan) + line / 2;
        reach(y - r, y + r);
      case 'ellipse':
        final y = number('cy', 0), r = number('ry', double.nan) + line / 2;
        reach(y - r, y + r);
      case 'line':
        final a = number('y1', 0), b = number('y2', 0);
        reach(math.min(a, b) - line / 2, math.max(a, b) + line / 2);
      case 'polygon' || 'polyline':
        final points = _numbers(at['points'] ?? '');
        if (points.isEmpty || points.length.isOdd) return null;
        // A sharp corner reaches past the middle of its line.
        for (var i = 1; i < points.length; i += 2) {
          reach(points[i] - line * 2, points[i] + line * 2);
        }
      case 'path':
        for (final step in _pen.allMatches(at['d'] ?? '')) {
          final (every, heights) = _steps[step[1]] ?? (-1, const <int>[]);
          final values = _numbers(step[2]!);
          if (every < 0 || (every > 0 && values.length % every != 0)) {
            return null;
          }
          for (var i = 0; every > 0 && i < values.length; i += every) {
            for (final y in heights) {
              reach(values[i + y] - line * 2, values[i + y] + line * 2);
            }
          }
        }
      case 'text' || 'tspan':
        final inside = tag[2] == 'tspan';
        baseline = number('y', inside ? baseline : 0) + number('dy', 0);
        reach(baseline - size * .8, baseline + size * .3);
      default:
        return null;
    }
    if (first.isNaN || last.isNaN) return null;
  }
  return first < last && last.isFinite ? (first, last) : null;
}
