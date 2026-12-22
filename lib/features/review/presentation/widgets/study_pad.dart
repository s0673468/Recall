import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/foot_key.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';

/// The foot of the study page. One yellow key shows the answer; it then draws
/// in to become Good, and the other three appear beside it. The thumb that
/// opened the answer is already resting on the most common one.
class StudyPad extends StatefulWidget {
  const StudyPad({
    super.key,
    required this.revealed,
    required this.enabled,
    required this.onReveal,
    required this.onRate,
  });

  final bool revealed;
  final bool enabled;
  final VoidCallback onReveal;
  final ValueChanged<Rating> onRate;

  static const labels = {
    Rating.again: 'Again',
    Rating.hard: 'Hard',
    Rating.good: 'Good',
    Rating.easy: 'Easy',
  };

  @override
  State<StudyPad> createState() => _StudyPadState();
}

class _StudyPadState extends State<StudyPad>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: widget.revealed ? 1 : 0,
    // Also counts the moment in which a second tap is ignored, so it runs at
    // full length when motion is reduced; then the keys just don't move.
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  void didUpdateWidget(StudyPad old) {
    super.didUpdateWidget(old);
    if (old.revealed == widget.revealed) return;
    if (widget.revealed) {
      _motion.forward();
    } else {
      _motion.reverse();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  /// A second tap this soon was meant for the key that was there before, so it
  /// never rates or reveals by accident.
  void _press(VoidCallback action) {
    if (_motion.isAnimating) return;
    action();
  }

  static List<Rect> _cells(
    Size size, {
    required bool spread,
    required bool grid,
  }) {
    if (grid) {
      final w = size.width / 2, h = size.height / 2;
      return [
        Rect.fromLTWH(0, 0, w, h),
        Rect.fromLTWH(w, 0, w, h),
        Rect.fromLTWH(0, h, w, h),
        Rect.fromLTWH(w, h, w, h),
      ];
    }
    // On a spread the fold falls between Hard and Good, so each hand has two.
    final stops = spread
        ? const [0.0, .25, .5, .8, 1.0]
        : const [0.0, .2, .4, .8, 1.0];
    return [
      for (var i = 0; i < 4; i++)
        Rect.fromLTRB(
          size.width * stops[i],
          0,
          size.width * stops[i + 1],
          size.height,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final spread = BookLayout.isSpread(context);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final inset = MediaQuery.viewPaddingOf(context).bottom;
    final still = HouseMotion.isDisabled(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // Large type gets two rows of two instead of shrinking the words.
        final grid = !spread && 17 * scale * 3.2 > width * .2;
        final short = MediaQuery.sizeOf(context).height < 500;
        final row = grid
            ? 32 + 24 * scale
            : short
            ? 60.0
            : BookLayout.keyHeight;
        final size = Size(width, (grid ? row * 2 : row) + inset);
        final cells = _cells(size, spread: spread, grid: grid);
        // On a spread the key lies under the page the answer will appear on.
        final whole = spread
            ? Rect.fromLTRB(size.width / 2, 0, size.width, size.height)
            : Offset.zero & size;

        Widget label(String text, Color color) =>
            Text(text, style: RecallType.ui(color, size: 17));

        Widget key(int index, Rating rating) {
          final cell = cells[index];
          final last = !grid || index > 1;
          return Positioned.fromRect(
            rect: Rect.fromLTRB(
              cell.left == 0 ? 0 : cell.left + .75,
              cell.top == 0 ? 0 : cell.top + .75,
              cell.right,
              cell.bottom,
            ),
            child: PadKey(
              key: ValueKey('study_rate_${rating.name}'),
              label: StudyPad.labels[rating]!,
              height: 0,
              bleed: last,
              color: palette.key,
              pressed: palette.keyDown,
              onColor: widget.enabled ? palette.ink : palette.faint,
              onPressed: widget.enabled
                  ? () => _press(() => widget.onRate(rating))
                  : null,
            ),
          );
        }

        return SizedBox.fromSize(
          size: size,
          child: AnimatedBuilder(
            animation: _motion,
            builder: (context, _) {
              final t = still
                  ? (widget.revealed ? 1.0 : 0.0)
                  : Curves.easeOutCubic.transform(_motion.value);
              final good = Rect.lerp(whole, cells[2], t)!;
              return Stack(
                children: [
                  Positioned.fill(
                    child: ExcludeFocus(
                      excluding: !widget.revealed,
                      child: IgnorePointer(
                        ignoring: !widget.revealed,
                        child: ExcludeSemantics(
                          excluding: !widget.revealed,
                          // The yellow key uncovers them on one page. On a
                          // spread nothing covers them, so they fade in.
                          child: Opacity(
                            opacity: spread ? t : (t == 0 ? 0 : 1),
                            child: Stack(
                              key: const ValueKey('study_rating_bar'),
                              children: [
                                key(0, Rating.again),
                                key(1, Rating.hard),
                                key(3, Rating.easy),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fromRect(
                    rect: Rect.fromLTRB(
                      lerpDouble(good.left, good.left + .75, t)!,
                      good.top,
                      good.right,
                      good.bottom,
                    ),
                    child: PadKey(
                      key: ValueKey(
                        widget.revealed
                            ? 'study_rate_good'
                            : 'study_show_answer',
                      ),
                      label: widget.revealed ? 'Good' : 'Show answer',
                      height: 0,
                      color: palette.accent,
                      pressed: palette.accentDown,
                      onColor: palette.onAccent,
                      onPressed: widget.revealed
                          ? (widget.enabled
                                ? () => _press(() => widget.onRate(Rating.good))
                                : null)
                          : () => _press(widget.onReveal),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          if (t < 1)
                            Opacity(
                              opacity: (1 - 2 * t).clamp(0, 1),
                              child: label('Show answer', palette.onAccent),
                            ),
                          if (t > 0)
                            Opacity(
                              opacity: (2 * t - 1).clamp(0, 1),
                              child: label('Good', palette.onAccent),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
