import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../book/book_layout.dart';
import 'app_frame.dart';

/// The top of a place: the name and its dot, always in the same corner, and at
/// most two quiet things to do on the right. It stays while the page scrolls.
class AppHead extends StatelessWidget {
  const AppHead({
    super.key,
    this.name,
    this.onUndo,
    this.onMenu,
    this.menuLabel = 'More options',
  });

  /// Left out inside an `AppFrame`, which knows it and may have it beside the
  /// page.
  final HouseName? name;

  /// The word shows only while it works.
  final VoidCallback? onUndo;

  /// Given the "…" itself, so a sheet can open right under it.
  final ValueChanged<BuildContext>? onMenu;

  /// What the "…" is called: where it leads, when it leads to one thing.
  final String menuLabel;

  @override
  Widget build(BuildContext context) {
    final frame = AppFrameName.maybeOf(context);
    return _HeadRow(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: name ?? (frame == null || frame.beside ? null : frame.name),
          ),
        ),
        if (onUndo != null)
          HeadAction(
            key: const Key('recall_study_undo'),
            label: 'Undo',
            onPressed: onUndo,
          ),
        if (onMenu case final onMenu?)
          Builder(
            builder: (button) => HouseMoreButton(
              label: menuLabel,
              onPressed: () => onMenu(button),
            ),
          ),
      ],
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
  Widget build(BuildContext context) => _HeadRow(
    children: [
      // The arrow itself starts on the margin.
      BackButton(
        key: const Key('recall_page_back'),
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          alignment: AlignmentDirectional.centerStart,
          fixedSize: const Size.square(HsLayout.touchTarget),
        ),
      ),
      Expanded(
        child: ExcludeSemantics(
          excluding: !shown,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: HouseMotion.fast,
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: HsType.name,
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class _HeadRow extends StatelessWidget {
  const _HeadRow({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final sides = MediaQuery.viewPaddingOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        HsLayout.pageMargin + sides.left,
        BookLayout.aboveHead(context),
        HsLayout.pageMargin + sides.right,
        0,
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.5,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HsLayout.touchTarget),
          child: Row(children: children),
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
      padding: const EdgeInsets.symmetric(horizontal: 12),
      foregroundColor: HsColors.soft,
    ),
    child: Text(label, maxLines: 1, softWrap: false),
  );
}
