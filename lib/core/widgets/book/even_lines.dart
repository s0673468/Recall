import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Sets a short passage in lines of about the same length, so it never ends on
/// one lonely word. It takes the narrowest measure that needs no more height,
/// whatever stands in the lines: words, formulas or both. A formula keeps its
/// size: the passage never gets narrower than the widest one.
class EvenLines extends SingleChildRenderObjectWidget {
  const EvenLines({
    super.key,
    required this.line,
    this.narrowest = .6,
    required super.child,
  });

  /// The height of one line of plain words.
  final double line;

  /// The least part of the full measure it may take. A heading can be narrow;
  /// running text only gives way enough to end on more than one word.
  final double narrowest;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEvenLines(line, narrowest);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderEvenLines)
    ..line = line
    ..narrowest = narrowest;
}

class _RenderEvenLines extends RenderProxyBox {
  _RenderEvenLines(this._line, this._narrowest);

  double _line;
  set line(double value) {
    if (value == _line) return;
    _line = value;
    markNeedsLayout();
  }

  double _narrowest;
  set narrowest(double value) {
    if (value == _narrowest) return;
    _narrowest = value;
    markNeedsLayout();
  }

  /// More than this is running text, which reads best at full measure.
  static const _most = 6.5;

  /// The widest formula in the passage as it was just laid out. In less room
  /// it would be drawn smaller, which looks like a passage that still fits.
  static double _widestPart(RenderObject passage) {
    var widest = 0.0;
    void measure(
      InlineSpan? text,
      List<TextBox> Function(TextSelection) boxesFor,
    ) {
      final plain = text?.toPlainText(includeSemanticsLabels: false) ?? '';
      for (final part in '\uFFFC'.allMatches(plain)) {
        final boxes = boxesFor(
          TextSelection(baseOffset: part.start, extentOffset: part.end),
        );
        for (final box in boxes) {
          widest = math.max(widest, box.right - box.left);
        }
      }
    }

    void visit(RenderObject object) {
      if (object is RenderParagraph) {
        measure(object.text, object.getBoxesForSelection);
      } else if (object is RenderEditable) {
        measure(object.text, object.getBoxesForSelection);
      } else {
        object.visitChildren(visit);
      }
    }

    visit(passage);
    return widest;
  }

  @override
  void performLayout() {
    final child = this.child!;
    final width = constraints.maxWidth;
    double height(double width) {
      child.layout(BoxConstraints(maxWidth: width), parentUsesSize: true);
      return child.size.height;
    }

    final full = height(width);
    if (width.isFinite && full > _line * 1.5 && full < _line * _most) {
      var low = math.max(width * _narrowest, _widestPart(child)), high = width;
      while (high - low > 4) {
        final middle = (low + high) / 2;
        height(middle) > full + .5 ? low = middle : high = middle;
      }
      // Always ends on a measure that was tried and fits.
      height(high);
    }
    size = constraints.constrain(Size(width, child.size.height));
  }
}
