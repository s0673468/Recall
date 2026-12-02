import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

/// A panel that also accepts a tap on the whole automatic-review card.
class RecallHeroPanel extends StatelessWidget {
  const RecallHeroPanel({
    super.key,
    required this.child,
    required this.onTap,
    required this.semanticsLabel,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticsLabel,
    button: true,
    enabled: onTap != null,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(HsRadius.panel),
      child: HousePanel(child: child),
    ),
  );
}

class RecallListGroup extends StatelessWidget {
  const RecallListGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      border: Border.symmetric(
        horizontal: BorderSide(color: HsColors.rule, width: HsStroke.rule),
      ),
    ),
    child: Column(
      children: [
        for (final (index, child) in children.indexed) ...[
          if (index > 0) const Divider(),
          child,
        ],
      ],
    ),
  );
}

/// Reserves room for asynchronously loaded deck counts.
class RecallListRow extends StatelessWidget {
  const RecallListRow({
    super.key,
    required this.title,
    this.subtitleWidget,
    this.trailing,
    required this.onTap,
  });

  final String title;
  final Widget? subtitleWidget;
  final Widget? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HouseRuledRow(
    title: title,
    trailing: subtitleWidget ?? trailing,
    chevron: true,
    onTap: onTap,
  );
}

class RecallStatePanel extends StatelessWidget {
  const RecallStatePanel({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => HousePanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: HsHeader.iconColor),
        const SizedBox(height: HsSpace.titleToContent),
        HouseSectionLabel(title),
        const SizedBox(height: HsSpace.relatedLines),
        HouseEmptyState(
          message: message,
          nextStep: actionLabel == null
              ? null
              : OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
        ),
      ],
    ),
  );
}
