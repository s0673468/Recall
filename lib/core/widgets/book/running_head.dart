import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import 'book_layout.dart';

/// The places in the book, for the running head at the top of every page.
class RecallPlaces extends InheritedWidget {
  const RecallPlaces({
    super.key,
    required this.labels,
    required this.index,
    required this.onSelect,
    required super.child,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelect;

  static RecallPlaces? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RecallPlaces>();

  @override
  bool updateShouldNotify(RecallPlaces old) =>
      index != old.index || labels != old.labels;
}

/// One line at the top of the page: where you are, where you can go, and at
/// most two quiet actions. It replaces the bottom bar and the side rail.
class RunningHead extends StatelessWidget {
  const RunningHead({
    super.key,
    required this.onMenu,
    this.onUndo,
    this.onEndpaper = false,
  });

  final VoidCallback onMenu;

  /// The word shows only while it works.
  final VoidCallback? onUndo;

  /// Set in the endpaper's own ink.
  final bool onEndpaper;

  static const _pad = 12.0;
  static const _target = 48.0;

  /// Large text grows the words until the line is full, and no further: the
  /// places, Undo and the menu always share one line. Undo has its room kept,
  /// so nothing moves when it comes and goes.
  double _scale(BuildContext context, List<String> words, double width) {
    final wanted = MediaQuery.textScalerOf(context).scale(16) / 16;
    var letters = 0.0;
    for (final word in words) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: RecallType.ui(Colors.black)),
        textDirection: TextDirection.ltr,
      )..layout();
      letters += painter.width;
      painter.dispose();
    }
    final room = width - _target - words.length * 2 * _pad - 2;
    final most = math.min(wanted, 1.5);
    return (room / letters).clamp(math.min(.85, most), most);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final places = RecallPlaces.maybeOf(context);
    final margin = BookLayout.margin(context);
    final ink = onEndpaper ? palette.onEndpaper : palette.ink;
    final soft = onEndpaper ? palette.onEndpaperSoft : palette.soft;
    final labels = places?.labels ?? const <String>[];
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: margin - _pad),
      child: LayoutBuilder(
        builder: (context, constraints) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(
              _scale(context, [...labels, 'Undo'], constraints.maxWidth),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: BookLayout.headHeight),
            child: Row(
              children: [
                for (final (index, label) in labels.indexed)
                  _Place(
                    label: label,
                    selected: index == places!.index,
                    color: index == places.index ? ink : soft,
                    mark: onEndpaper ? palette.onEndpaper : palette.accent,
                    onTap: () => places.onSelect(index),
                  ),
                const Spacer(),
                if (onUndo != null)
                  HeadAction(
                    key: const Key('recall_study_undo'),
                    label: 'Undo',
                    color: ink,
                    onPressed: onUndo,
                  ),
                SizedBox.square(
                  dimension: _target,
                  child: IconButton(
                    tooltip: 'More options',
                    color: onEndpaper ? ink : soft,
                    icon: const Icon(Icons.more_horiz),
                    onPressed: onMenu,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Place extends StatelessWidget {
  const _Place({
    required this.label,
    required this.selected,
    required this.color,
    required this.mark,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color color;
  final Color mark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
    onTap: onTap,
    excludeSemantics: true,
    child: InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: RunningHead._pad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 5),
              Text(label, style: RecallType.ui(color)),
              const SizedBox(height: 3),
              SizedBox(
                width: 18,
                height: 2,
                child: selected ? ColoredBox(color: mark) : null,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A quiet word at the right of the running head, such as Undo.
class HeadAction extends StatelessWidget {
  const HeadAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.color,
  });

  final String label;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: color ?? context.palette.ink,
      padding: const EdgeInsets.symmetric(horizontal: RunningHead._pad),
    ),
    child: Text(label),
  );
}
