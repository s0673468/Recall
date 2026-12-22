import 'dart:async';

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';

/// What the dot after the name says. Still means all is well.
enum AppPulse { well, working, needsYou }

/// The name, with a sand dot for a full stop. The dot is the app's only status
/// light: it breathes while something loads and turns peach when something
/// needs him. Then a tap on the name says what, in [message].
class AppName extends StatelessWidget {
  const AppName({
    super.key,
    this.name = 'Recall',
    this.pulse = AppPulse.well,
    this.message,
  });

  final String name;
  final AppPulse pulse;
  final String? message;

  static const _dot = 6.0;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tell = pulse == AppPulse.needsYou && message != null;
    final style = RecallType.name(palette);
    final word = Text.rich(
      TextSpan(
        text: name,
        children: [
          // Stands on the line like the full stop it is.
          WidgetSpan(
            alignment: PlaceholderAlignment.aboveBaseline,
            baseline: TextBaseline.alphabetic,
            child: Padding(
              padding: const EdgeInsets.only(left: 2.5),
              child: _Dot(
                size: _dot,
                color: tell ? palette.care : palette.accent,
                breathing: pulse == AppPulse.working,
              ),
            ),
          ),
        ],
      ),
      maxLines: 1,
      softWrap: false,
      style: style,
    );
    return Semantics(
      container: true,
      header: true,
      button: tell,
      liveRegion: tell,
      label: switch (pulse) {
        AppPulse.well => name,
        AppPulse.working => '$name, working',
        AppPulse.needsYou => '$name. ${message ?? 'Something needs you.'}',
      },
      onTap: tell ? () => _say(context) : null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tell ? () => _say(context) : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: 1,
            heightFactor: 1,
            child: word,
          ),
        ),
      ),
    );
  }

  void _say(BuildContext context) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message!)));
}

class _Dot extends StatefulWidget {
  const _Dot({
    required this.size,
    required this.color,
    required this.breathing,
  });

  final double size;
  final Color color;
  final bool breathing;

  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  Timer? _start;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_Dot old) {
    super.didUpdateWidget(old);
    if (old.breathing != widget.breathing) _sync();
  }

  /// Most waits are over before anyone could notice, so the dot only starts
  /// to breathe when one lasts.
  void _sync() {
    _start?.cancel();
    if (!widget.breathing) {
      _breath.value = 0;
      return;
    }
    _start = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      if (HouseMotion.isDisabled(context)) {
        _breath.value = 1;
      } else {
        _breath.repeat(reverse: true);
      }
    });
  }

  @override
  void dispose() {
    _start?.cancel();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _breath,
    builder: (context, _) {
      final glow = Curves.easeInOut.transform(_breath.value);
      return SizedBox.square(
        dimension: widget.size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color,
            boxShadow: [
              if (glow > 0) ...[
                BoxShadow(
                  color: widget.color.withValues(alpha: .16 * glow),
                  spreadRadius: 4,
                ),
                BoxShadow(
                  color: widget.color.withValues(alpha: .28 * glow),
                  blurRadius: 13,
                  spreadRadius: 4,
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
