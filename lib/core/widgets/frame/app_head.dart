import 'package:flutter/material.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import '../book/book_layout.dart';
import 'app_name.dart';
import 'app_places.dart';

/// The top of a place: the name and its dot, always in the same corner, and at
/// most two quiet things to do on the right.
class AppHead extends StatelessWidget {
  const AppHead({
    super.key,
    required this.onMenu,
    this.onUndo,
    this.pulse = AppPulse.well,
    this.message,
  });

  final VoidCallback onMenu;

  /// The word shows only while it works.
  final VoidCallback? onUndo;
  final AppPulse pulse;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final sides = MediaQuery.viewPaddingOf(context);
    return Padding(
      padding: EdgeInsets.only(
        left: AppPlaces.margin + sides.left,
        // The dots of the menu end on the page's edge.
        right: AppPlaces.margin + sides.right - 13,
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.5,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: BookLayout.headHeight),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AppName(pulse: pulse, message: message),
                ),
              ),
              if (onUndo != null)
                HeadAction(
                  key: const Key('recall_study_undo'),
                  label: 'Undo',
                  onPressed: onUndo,
                ),
              SizedBox.square(
                dimension: 48,
                child: IconButton(
                  tooltip: 'More options',
                  color: context.palette.soft,
                  icon: const Icon(Icons.more_horiz),
                  onPressed: onMenu,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The top of a page opened over another one: the way back and what it is.
class PageHead extends StatelessWidget {
  const PageHead({super.key, required this.title, this.shown = true});

  final String title;

  /// Off while the page itself still shows its title in large.
  final bool shown;

  @override
  Widget build(BuildContext context) {
    final sides = MediaQuery.viewPaddingOf(context);
    return Padding(
      padding: EdgeInsets.only(
        left: AppPlaces.margin + sides.left - 12,
        right: AppPlaces.margin + sides.right,
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.5,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: BookLayout.headHeight),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 48,
                child: IconButton(
                  key: const Key('recall_page_back'),
                  tooltip: 'Back',
                  color: context.palette.soft,
                  icon: const Icon(Icons.arrow_back, size: 22),
                  onPressed: () => Navigator.maybePop(context),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: ExcludeSemantics(
                  excluding: !shown,
                  child: AnimatedOpacity(
                    opacity: shown ? 1 : 0,
                    duration: const Duration(milliseconds: 120),
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: RecallType.pageTitle(context.palette),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A quiet word at the right of a head, such as Undo.
class HeadAction extends StatelessWidget {
  const HeadAction({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      minimumSize: const Size.square(48),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      foregroundColor: context.palette.soft,
    ),
    child: Text(label, maxLines: 1, softWrap: false),
  );
}
