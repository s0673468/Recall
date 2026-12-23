import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import 'book_layout.dart';

typedef SheetItem = ({String value, String label});

/// A short list of things to do, in the family's sheet: at the foot of a phone,
/// and right [under] the button that opened it where the foot is far from the
/// hand. Groups are separated by a rule; Back, a swipe or a tap outside puts it
/// away. On a phone held sideways one list is taller than the screen and its end
/// would be out of sight, so there the groups stand side by side at the foot.
Future<String?> showBookSheet(
  BuildContext context, {
  String? title,
  BuildContext? under,
  required List<List<SheetItem>> groups,
}) {
  final filled = [
    for (final group in groups)
      if (group.isNotEmpty) group,
  ];
  return showHouseSheet<String>(
    context,
    title: title,
    under: filled.length > 1 && BookLayout.isLow(context) ? null : under,
    builder: (_) => _Items(filled),
  );
}

class _Items extends StatelessWidget {
  const _Items(this.groups);

  final List<List<SheetItem>> groups;

  /// Two columns narrower than this would break most of the words.
  static const _sideBySide = 440.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, space) =>
        BookLayout.isLow(context) && space.maxWidth >= _sideBySide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (index, group) in groups.indexed) ...[
                if (index > 0) const SizedBox(width: HsSpace.betweenSections),
                Expanded(child: _Group(group)),
              ],
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, group) in groups.indexed) ...[
                if (index > 0)
                  const Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: HsSpace.relatedLines,
                    ),
                    child: Divider(color: HsColors.lift2),
                  ),
                _Group(group),
              ],
            ],
          ),
  );
}

class _Group extends StatelessWidget {
  const _Group(this.items);

  final List<SheetItem> items;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final item in items)
        HouseRuledRow(
          title: item.label,
          onTap: () => Navigator.pop(context, item.value),
        ),
    ],
  );
}
