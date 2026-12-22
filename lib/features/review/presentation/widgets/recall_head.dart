import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../../../core/widgets/frame/app_head.dart';
import '../../../../core/widgets/frame/app_name.dart';
import '../../application/review_controller.dart';

/// The head of Study, Read and Stats. Its dot is the only place that says how
/// Recall itself is doing.
class RecallHead extends StatelessWidget {
  const RecallHead({
    super.key,
    required this.controller,
    required this.onMenu,
    this.onUndo,
  });

  final ReviewController controller;
  final VoidCallback onMenu;
  final VoidCallback? onUndo;

  static const unsent = kIsWeb
      ? 'Some reviews couldn’t be sent. They’re safe in this browser, and '
            'Recall tries again when you next open it.'
      : 'Some reviews couldn’t be sent. They’re safe on this phone, and '
            'Recall tries again when you next open it.';

  @override
  Widget build(BuildContext context) => SafeArea(
    left: false,
    right: false,
    bottom: false,
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final state = controller.state;
        return AppHead(
          onMenu: onMenu,
          onUndo: onUndo,
          pulse: state.syncErrors > 0
              ? AppPulse.needsYou
              : state.loading
              ? AppPulse.working
              : AppPulse.well,
          message: state.syncErrors > 0 ? unsent : null,
        );
      },
    ),
  );
}
