import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Unfolding or turning the phone sets every line anew, so the same distance
/// from the top is another sentence. This keeps the paragraph at the top of the
/// screen where it was. It goes inside a scroll view, around its [children]. A
/// lazy list needs none of this: it keeps the rows it has.
class KeepsPlace extends StatefulWidget {
  const KeepsPlace({super.key, required this.children});

  final List<Widget> children;

  @override
  State<KeepsPlace> createState() => _KeepsPlaceState();
}

class _KeepsPlaceState extends State<KeepsPlace> {
  final _column = GlobalKey();
  double? _width;

  /// The children's tops and heights, in order.
  List<(double, double)> _lines() {
    final column = _column.currentContext?.findRenderObject();
    if (column is! RenderFlex || !column.hasSize) return const [];
    return [
      for (final child in column.getChildrenAsList())
        ((child.parentData! as FlexParentData).offset.dy, child.size.height),
    ];
  }

  void _hold() {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null || !position.hasPixels || position.pixels <= 0) return;
    final at = position.pixels;
    final before = _lines();
    var index = before.lastIndexWhere((line) => line.$1 <= at);
    if (index < 0) return;
    final (top, height) = before[index];
    final share = height == 0 ? 0.0 : ((at - top) / height).clamp(0.0, 1.0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final after = _lines();
      if (index >= after.length) index = after.length - 1;
      if (index < 0) return;
      final (top, height) = after[index];
      position.jumpTo(
        (top + height * share).clamp(0.0, position.maxScrollExtent),
      );
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) {
      // The old lines are still in place while the new width comes in.
      if (_width != null && _width != room.maxWidth) _hold();
      _width = room.maxWidth;
      return Column(
        key: _column,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: widget.children,
      );
    },
  );
}
