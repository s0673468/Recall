import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

typedef SheetItem = ({String value, String label});

/// A short list of things to do, in the family's sheet: at the foot of a phone,
/// and right [under] the button that opened it where the foot is far from the
/// hand. Groups are separated by a rule; Back, a swipe or a tap outside puts it
/// away.
Future<String?> showBookSheet(
  BuildContext context, {
  String? title,
  BuildContext? under,
  required List<List<SheetItem>> groups,
}) => showHouseSheet<String>(
  context,
  title: title,
  under: under,
  builder: (_) => _Items(groups),
);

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
