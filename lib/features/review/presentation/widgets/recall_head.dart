import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/widgets/frame/app_frame.dart';
import '../../../../core/widgets/frame/app_head.dart';
import '../../../../theme/ui_tokens.dart';
import '../../application/review_controller.dart';

/// Recall's name. Its dot is the only place that says how Recall itself is
/// doing, and only [builder]'s part of the screen follows it.
class RecallName extends StatefulWidget {
  const RecallName({
    super.key,
    required this.controller,
    required this.builder,
  });

  final ReviewController controller;
  final Widget Function(BuildContext context, HouseName name) builder;

  static const unsent = kIsWeb
      ? 'Some reviews couldn’t be sent. They’re safe in this browser, and '
            'Recall tries again when you next open it.'
      : 'Some reviews couldn’t be sent. They’re safe on this phone, and '
            'Recall tries again when you next open it.';

  /// Most waits are over before anyone could notice, so the dot only starts to
  /// breathe when one lasts.
  static const patience = Duration(milliseconds: 400);

  @override
  State<RecallName> createState() => _RecallNameState();
}

class _RecallNameState extends State<RecallName> {
  Timer? _wait;
  late var _dot = _now == HouseDot.working ? HouseDot.still : _now;

  HouseDot get _now {
    final state = widget.controller.state;
    return state.syncErrors > 0
        ? HouseDot.needsYou
        : state.loading
        ? HouseDot.working
        : HouseDot.still;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_follow);
    _follow();
  }

  @override
  void didUpdateWidget(RecallName old) {
    super.didUpdateWidget(old);
    if (old.controller == widget.controller) return;
    old.controller.removeListener(_follow);
    widget.controller.addListener(_follow);
    _follow();
  }

  void _follow() {
    final now = _now;
    if (now == HouseDot.working && now != _dot) {
      _wait ??= Timer(RecallName.patience, () => _show(_now));
    } else {
      _show(now);
    }
  }

  void _show(HouseDot dot) {
    _wait?.cancel();
    _wait = null;
    if (dot != _dot) setState(() => _dot = dot);
  }

  @override
  void dispose() {
    _wait?.cancel();
    widget.controller.removeListener(_follow);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    HouseName(
      recallAppName,
      dot: _dot,
      says: _dot == HouseDot.needsYou ? RecallName.unsent : null,
    ),
  );
}

/// The head of Study, Read and Stats.
class RecallHead extends StatelessWidget {
  const RecallHead({
    super.key,
    required this.controller,
    required this.onMenu,
    this.menuLabel = 'More options',
    this.onUndo,
  });

  final ReviewController controller;
  final ValueChanged<BuildContext> onMenu;
  final String menuLabel;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) => SafeArea(
    left: false,
    right: false,
    bottom: false,
    child: AppFrameName.maybeOf(context) != null
        ? AppHead(onMenu: onMenu, menuLabel: menuLabel, onUndo: onUndo)
        // On its own, without the words around it.
        : RecallName(
            controller: controller,
            builder: (_, name) => AppHead(
              name: name,
              onMenu: onMenu,
              menuLabel: menuLabel,
              onUndo: onUndo,
            ),
          ),
  );
}
