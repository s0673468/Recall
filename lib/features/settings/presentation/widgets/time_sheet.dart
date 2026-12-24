import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../theme/recall_palette.dart';

/// Asks for a time of day with two wheels under the thumb. Null when he puts
/// the sheet away.
Future<TimeOfDay?> showTimeSheet(
  BuildContext context, {
  required String title,
  required TimeOfDay initial,
}) => showHouseSheet<TimeOfDay>(
  context,
  title: title,
  builder: (_) => _TimeWheels(initial: initial),
);

class _TimeWheels extends StatefulWidget {
  const _TimeWheels({required this.initial});

  final TimeOfDay initial;

  @override
  State<_TimeWheels> createState() => _TimeWheelsState();
}

class _TimeWheelsState extends State<_TimeWheels> {
  /// Nobody plans his day to the minute, but a time he had stays as it was.
  late final _minutes = {
    for (var minute = 0; minute < 60; minute += 5) minute,
    widget.initial.minute,
  }.toList()..sort();

  late int _hour = widget.initial.hour;
  late int _minute = widget.initial.minute;

  @override
  Widget build(BuildContext context) {
    final all24 = MediaQuery.alwaysUse24HourFormatOf(context);
    String two(int number) => '$number'.padLeft(2, '0');
    String hour(int hour) => all24
        ? two(hour)
        : '${hour % 12 == 0 ? 12 : hour % 12} ${hour < 12 ? 'AM' : 'PM'}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              flex: 3,
              child: _Wheel(
                key: const Key('recall_time_hour'),
                label: 'Hour',
                align: Alignment.centerRight,
                words: [for (var h = 0; h < 24; h++) hour(h)],
                initial: _hour,
                onChanged: (index) => _hour = index,
              ),
            ),
            const SizedBox(width: 28),
            Expanded(
              flex: 2,
              child: _Wheel(
                key: const Key('recall_time_minute'),
                label: 'Minutes',
                align: Alignment.centerLeft,
                words: [for (final minute in _minutes) two(minute)],
                initial: _minutes.indexOf(_minute),
                onChanged: (index) => _minute = _minutes[index],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        HouseMainButton(
          key: const Key('recall_time_set'),
          label: 'Set',
          onPressed: () =>
              Navigator.pop(context, TimeOfDay(hour: _hour, minute: _minute)),
        ),
      ],
    );
  }
}

/// A drum of words that rolls, has weight and clicks from one to the next.
class _Wheel extends StatefulWidget {
  const _Wheel({
    super.key,
    required this.label,
    required this.words,
    required this.initial,
    required this.align,
    required this.onChanged,
  });

  final String label;
  final List<String> words;
  final int initial;
  final Alignment align;
  final ValueChanged<int> onChanged;

  @override
  State<_Wheel> createState() => _WheelState();
}

class _WheelState extends State<_Wheel> {
  /// It goes round and round, so it starts far from either end.
  late final int _count = widget.words.length;
  late final _roll = FixedExtentScrollController(
    initialItem: 1000 * _count + widget.initial,
  );
  late int _at = widget.initial;

  void _moved(int item) {
    final at = item % _count;
    if (at == _at) return;
    setState(() => _at = at);
    if (recallRunsAsNativeMobile()) unawaited(HapticFeedback.selectionClick());
    widget.onChanged(at);
  }

  void _step(int by) {
    final item = _roll.selectedItem + by;
    final duration = HouseMotion.duration(context, HouseMotion.base);
    // With motion turned off it goes there at once.
    if (duration == Duration.zero) return _roll.jumpToItem(item);
    unawaited(
      _roll.animateToItem(
        item,
        duration: duration,
        curve: HouseMotion.standard,
      ),
    );
  }

  @override
  void dispose() {
    _roll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    String next(int by) => widget.words[(_at + by) % _count];
    return Semantics(
      container: true,
      label: widget.label,
      value: widget.words[_at],
      increasedValue: next(1),
      decreasedValue: next(-1),
      onIncrease: () => _step(1),
      onDecrease: () => _step(-1),
      excludeSemantics: true,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.35,
        child: Builder(
          builder: (context) {
            final extent = MediaQuery.textScalerOf(context).scale(52);
            return SizedBox(
              height: extent * 3.6,
              // It rolls away into the dark above and below.
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (area) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x00FFFFFF),
                    Color(0xFFFFFFFF),
                    Color(0xFFFFFFFF),
                    Color(0x00FFFFFF),
                  ],
                  stops: [.02, .34, .66, .98],
                ).createShader(area),
                child: ListWheelScrollView.useDelegate(
                  controller: _roll,
                  itemExtent: extent,
                  diameterRatio: 1.5,
                  physics: const FixedExtentScrollPhysics(),
                  onSelectedItemChanged: _moved,
                  childDelegate: ListWheelChildBuilderDelegate(
                    builder: (context, item) {
                      final at = item % _count;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _step(item - _roll.selectedItem),
                        child: Align(
                          alignment: widget.align,
                          child: AnimatedDefaultTextStyle(
                            duration: HouseMotion.duration(
                              context,
                              HouseMotion.fast,
                            ),
                            style: HsType.display.copyWith(
                              fontSize: 40,
                              height: 1.1,
                              color: at == _at ? palette.ink : palette.quiet,
                            ),
                            child: Text(widget.words[at], maxLines: 1),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
