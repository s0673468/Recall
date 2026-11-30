import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

/// Fades within a Recall screen and keeps outgoing controls inert.
class RecallContentSwap extends StatelessWidget {
  const RecallContentSwap({
    super.key,
    required this.child,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: HouseMotion.duration(context, HsMotion.base),
    reverseDuration: HouseMotion.duration(context, HsMotion.fast),
    switchInCurve: HsMotion.standard,
    switchOutCurve: HsMotion.accelerate,
    layoutBuilder: (currentChild, previousChildren) => Stack(
      alignment: alignment,
      children: [...previousChildren, ?currentChild],
    ),
    transitionBuilder: (child, animation) => AnimatedBuilder(
      animation: animation,
      child: FadeTransition(opacity: animation, child: child),
      builder: (context, animatedChild) {
        final exiting = animation.status == AnimationStatus.reverse;
        return ExcludeFocus(
          excluding: exiting,
          child: IgnorePointer(
            ignoring: exiting,
            child: ExcludeSemantics(excluding: exiting, child: animatedChild),
          ),
        );
      },
    ),
    child: child,
  );
}
