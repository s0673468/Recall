import 'package:flutter/widgets.dart';

import '../../data/card_image_cache.dart';

class CardImageScope extends InheritedWidget {
  const CardImageScope({
    super.key,
    required this.cache,
    required this.owner,
    required super.child,
  });

  final CardImageCache cache;
  final String? owner;

  static CardImageScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CardImageScope>();

  @override
  bool updateShouldNotify(CardImageScope oldWidget) =>
      cache != oldWidget.cache || owner != oldWidget.owner;
}
