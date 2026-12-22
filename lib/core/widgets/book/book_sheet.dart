import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import 'book_layout.dart';

typedef SheetItem = ({String value, String label});

/// A short list of things to do: the family's sheet at the foot of a phone,
/// and the same sheet under the "…" when two pages lie open, where the foot is
/// far from the hand. Groups are separated by a rule; Back, a swipe or a tap
/// outside puts it away.
Future<String?> showBookSheet(
  BuildContext context, {
  String? title,
  required List<List<SheetItem>> groups,
}) {
  final items = _Items(groups);
  if (!BookLayout.isSpread(context)) {
    return showHouseSheet<String>(context, title: title, builder: (_) => items);
  }
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: HsColors.scrim,
    transitionDuration: HouseMotion.duration(context, HouseMotion.fast),
    transitionBuilder: (_, motion, _, child) =>
        FadeTransition(opacity: motion, child: child),
    pageBuilder: (dialog, _, _) => SafeArea(
      child: Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: EdgeInsets.only(
            top: BookLayout.aboveHead(dialog) + HsLayout.touchTarget,
            right: HsLayout.pageMargin + MediaQuery.viewPaddingOf(dialog).right,
            bottom: HsSpace.titleToContent,
          ),
          child: SizedBox(
            width: 352,
            child: Material(
              color: HsColors.lift,
              borderRadius: const BorderRadius.all(
                Radius.circular(HsRadius.sheet),
              ),
              clipBehavior: Clip.antiAlias,
              child: HouseLifted(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: HsLayout.pageMargin,
                    vertical: HsSpace.titleToContent,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (title != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: HsSpace.relatedLines,
                          ),
                          child: HouseSectionLabel(title),
                        ),
                      items,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Items extends StatelessWidget {
  const _Items(this.groups);

  final List<List<SheetItem>> groups;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, group)
          in groups.where((group) => group.isNotEmpty).indexed) ...[
        if (index > 0)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: HsSpace.relatedLines),
            child: Divider(color: HsColors.lift2),
          ),
        for (final item in group)
          HouseRuledRow(
            title: item.label,
            onTap: () => Navigator.pop(context, item.value),
          ),
      ],
    ],
  );
}
