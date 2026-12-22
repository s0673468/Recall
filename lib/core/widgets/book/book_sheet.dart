import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_motion.dart';
import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import 'book_layout.dart';

typedef SheetItem = ({String value, String label});

/// A short list of things to do, on a lifted sheet over the page: at the foot of
/// a phone, under the "…" on a spread. Groups are separated by a rule;
/// Back, a swipe or a tap outside puts it away.
Future<String?> showBookSheet(
  BuildContext context, {
  String? title,
  required List<List<SheetItem>> groups,
}) {
  final still = HouseMotion.isDisabled(context);
  if (BookLayout.isSpread(context)) {
    return showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: HsColors.scrim,
      transitionDuration: still ? Duration.zero : RecallMotion.touch,
      transitionBuilder: (_, motion, _, child) =>
          FadeTransition(opacity: motion, child: child),
      pageBuilder: (dialog, _, _) => SafeArea(
        child: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: EdgeInsets.only(
              top: BookLayout.aboveHead(dialog) + HsLayout.touchTarget,
              right:
                  HsLayout.pageMargin + MediaQuery.viewPaddingOf(dialog).right,
              bottom: 16,
            ),
            child: SizedBox(
              width: 340,
              child: Material(
                color: dialog.palette.lift,
                borderRadius: const BorderRadius.all(
                  Radius.circular(HsRadius.sheet),
                ),
                clipBehavior: Clip.antiAlias,
                child: _Slip(
                  title: title,
                  groups: groups,
                  margin: HsLayout.pageMargin,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    sheetAnimationStyle: still
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            curve: RecallMotion.curve,
            duration: RecallMotion.open,
            reverseDuration: RecallMotion.touch,
          ),
    builder: (sheet) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(sheet).height * .86,
      ),
      child: _Slip(
        title: title,
        groups: groups,
        margin: BookLayout.margin(sheet),
        foot: MediaQuery.viewPaddingOf(sheet).bottom,
      ),
    ),
  );
}

class _Slip extends StatelessWidget {
  const _Slip({
    required this.title,
    required this.groups,
    required this.margin,
    this.foot = 0,
  });

  final String? title;
  final List<List<SheetItem>> groups;
  final double margin;
  final double foot;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SingleChildScrollView(
      padding: EdgeInsets.only(top: 16, bottom: 16 + foot),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title case final title?)
            Padding(
              padding: EdgeInsets.fromLTRB(margin, 12, margin, 12),
              child: Text(title, style: RecallType.sheetTitle(palette)),
            ),
          for (final (index, group)
              in groups.where((group) => group.isNotEmpty).indexed) ...[
            if (index > 0)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: margin, vertical: 8),
                child: ColoredBox(
                  color: palette.liftDown,
                  child: const SizedBox(height: 1),
                ),
              ),
            for (final item in group)
              InkWell(
                onTap: () => Navigator.pop(context, item.value),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 54),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: margin,
                      vertical: 8,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      heightFactor: 1,
                      child: Text(
                        item.label,
                        style: RecallType.entry(palette.ink),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
