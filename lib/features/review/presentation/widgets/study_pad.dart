import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/frame/main_button.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';

/// The main button of the study page, from the first card to the last page. One
/// sand key shows the answer; it then draws in to become Good on a strip with
/// the other three. The thumb that opened the answer is already resting on the
/// most common one. Whichever he presses grows into the next key, so it is
/// under his thumb again.
class StudyPad extends StatefulWidget {
  const StudyPad({
    super.key,
    this.label = 'Show answer',
    required this.revealed,
    this.rated = Rating.good,
    required this.enabled,
    required this.onReveal,
    required this.onRate,
  });

  /// What the whole key does while there is nothing to rate.
  final String label;
  final bool revealed;

  /// The key the next one grows out of.
  final Rating rated;
  final bool enabled;
  final VoidCallback onReveal;
  final ValueChanged<Rating> onRate;

  static const labels = {
    Rating.again: 'Again',
    Rating.hard: 'Hard',
    Rating.good: 'Good',
    Rating.easy: 'Easy',
  };

  /// How long a fresh answer can't be rated yet. A slow double tap on the key
  /// that showed it is a quarter of a second long.
  static const settling = Duration(milliseconds: 500);

  @override
  State<StudyPad> createState() => StudyPadState();
}

class StudyPadState extends State<StudyPad> with TickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: HouseMotion.base,
    value: widget.revealed ? 1 : 0,
    // Also counts the moment in which a second tap is ignored, so it runs at
    // full length when motion is reduced; then the keys just don't move.
    animationBehavior: AnimationBehavior.preserve,
  );
  late final AnimationController _settling;

  /// Whether the answer came up so shortly ago that a second press of the same
  /// key can't be meant as a rating.
  bool get settling => widget.revealed && _settling.isAnimating;

  @override
  void initState() {
    super.initState();
    _settling = AnimationController(
      vsync: this,
      duration: StudyPad.settling,
      animationBehavior: AnimationBehavior.preserve,
    );
  }

  @override
  void didUpdateWidget(StudyPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revealed == widget.revealed) return;
    if (widget.revealed) {
      _motion.forward();
      _settling.forward(from: 0);
    } else {
      _motion.reverse();
      _settling.stop();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    _settling.dispose();
    super.dispose();
  }

  /// A second tap this soon was meant for the key that was there before, so it
  /// never rates or reveals by accident. The keys look and give way as always.
  void _press(VoidCallback action) {
    if (settling) return;
    if (!widget.revealed && _motion.isAnimating && _motion.value > .1) return;
    action();
  }

  static const _parts = 3 + HsSplit.mainFlex;

  /// The strip's four parts: Good is the widest. Large type gets two rows of
  /// two instead of smaller words.
  static List<Rect> _cells(Size size, {required bool grid}) {
    if (grid) {
      final w = size.width / 2, h = size.height / 2;
      return [
        Rect.fromLTWH(0, 0, w, h),
        Rect.fromLTWH(w, 0, w, h),
        Rect.fromLTWH(0, h, w, h),
        Rect.fromLTWH(w, h, w, h),
      ];
    }
    const main = HsSplit.mainFlex, all = _parts;
    const stops = [0.0, 1 / all, 2 / all, (2 + main) / all, 1.0];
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
    final still = HouseMotion.isDisabled(context);
    return Padding(
      // On a spread the strip belongs to the page the answer appears on.
      padding: MainAction.around(context, bar: !spread, facing: spread),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final grid = 16 * scale * 3 > width / _parts;
          final row = scale <= 1.2 ? MainAction.height : 34 + 24 * scale;
          final size = Size(width, grid ? row * 2 : row);
          final cells = _cells(size, grid: grid);

          Widget key(int index, Rating rating) => Positioned.fromRect(
            rect: cells[index],
            child: PadKey(
              key: ValueKey('study_rate_${rating.name}'),
              label: StudyPad.labels[rating]!,
              color: Colors.transparent,
              pressed: palette.liftDown,
              onColor: widget.enabled ? palette.soft : palette.quiet,
              onPressed: widget.enabled
                  ? () => _press(() => widget.onRate(rating))
                  : null,
            ),
          );

          Widget word(String text) =>
              Text(text, style: RecallType.key(palette.onAccent, strong: true));

          return SizedBox.fromSize(
            size: size,
            child: AnimatedBuilder(
              animation: _motion,
              builder: (context, _) {
                final t = still
                    ? (widget.revealed ? 1.0 : 0.0)
                    : widget.revealed
                    ? Curves.easeOutCubic.transform(_motion.value)
                    // As quick off the mark on the way back.
                    : 1 - Curves.easeOutCubic.transform(1 - _motion.value);
                final from = widget.revealed ? Rating.good : widget.rated;
                final good = Rect.lerp(
                  Offset.zero & size,
                  cells[from.index],
                  t,
                )!;
                return Stack(
                  children: [
                    Positioned.fill(
                      child: ExcludeFocus(
                        excluding: !widget.revealed,
                        child: IgnorePointer(
                          ignoring: !widget.revealed,
                          child: ExcludeSemantics(
                            excluding: !widget.revealed,
                            // The sand key uncovers the strip as it draws in.
                            child: Opacity(
                              opacity: t == 0 ? 0 : 1,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: palette.lift,
                                  borderRadius: const BorderRadius.all(
                                    MainAction.radius,
                                  ),
                                ),
                                child: Stack(
                                  key: const ValueKey('study_rating_bar'),
                                  children: [
                                    key(0, Rating.again),
                                    key(1, Rating.hard),
                                    if (from != Rating.good)
                                      Positioned.fromRect(
                                        rect: cells[2],
                                        child: Center(
                                          child: Text(
                                            'Good',
                                            style: RecallType.key(palette.soft),
                                          ),
                                        ),
                                      ),
                                    key(3, Rating.easy),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fromRect(
                      rect: good,
                      child: PadKey(
                        key: ValueKey(
                          widget.revealed
                              ? 'study_rate_good'
                              : 'study_show_answer',
                        ),
                        label: widget.revealed ? 'Good' : widget.label,
                        color: palette.accent,
                        pressed: palette.accentDown,
                        onColor: palette.onAccent,
                        onPressed: widget.revealed
                            ? (widget.enabled
                                  ? () =>
                                        _press(() => widget.onRate(Rating.good))
                                  : null)
                            : () => _press(widget.onReveal),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            if (t < 1)
                              Opacity(
                                opacity: (1 - 2 * t).clamp(0, 1),
                                child: word(widget.label),
                              ),
                            if (t > 0)
                              Opacity(
                                opacity: (2 * t - 1).clamp(0, 1),
                                child: word(StudyPad.labels[from]!),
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
      ),
    );
  }
}
