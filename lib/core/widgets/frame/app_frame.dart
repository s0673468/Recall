import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../book/book_layout.dart';

/// The page with the family's words around it: along the bottom on a phone,
/// folded or unfolded, and down the left side of a laptop window or a phone
/// lying down, with the name above them. [child] measures itself
/// by the room that is left.
class AppFrame extends StatelessWidget {
  const AppFrame({
    super.key,
    required this.name,
    required this.labels,
    required this.index,
    required this.onSelect,
    required this.child,
  });

  final HouseName name;
  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final beside = HouseRoom.wordsBeside(MediaQuery.sizeOf(context));
    // The kit leaves room for a tall phone's camera; a low window has none.
    final lift = beside && BookLayout.isLow(context)
        ? MediaQuery.viewPaddingOf(context).top +
              HsSpace.grid -
              houseTopSpace(context)
        : 0.0;
    return AppPlace(
      index: index,
      child: BookArea(
        spread: BookLayout.fitsSpread(context),
        child: SafeArea(
          top: false,
          bottom: false,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (beside)
                Transform.translate(
                  offset: Offset(0, lift),
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.5,
                    child: HouseWordsSide(
                      name: name,
                      places: labels,
                      current: index,
                      onPlace: onSelect,
                    ),
                  ),
                ),
              Expanded(
                key: const ValueKey('page'),
                child: Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, room) {
                          final media = MediaQuery.of(context);
                          return MediaQuery(
                            data: media
                                .removeViewPadding(
                                  removeLeft: true,
                                  removeRight: true,
                                  // The bar already stands on the gesture area.
                                  removeBottom: !beside,
                                )
                                .copyWith(
                                  size: Size(room.maxWidth, media.size.height),
                                ),
                            child: AppFrameName(
                              name: name,
                              beside: beside,
                              child: child,
                            ),
                          );
                        },
                      ),
                    ),
                    if (!beside)
                      HouseWordsBar(
                        places: labels,
                        current: index,
                        onPlace: onSelect,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the frame tells the heads inside it about the name.
class AppFrameName extends InheritedWidget {
  const AppFrameName({
    super.key,
    required this.name,
    required this.beside,
    required super.child,
  });

  final HouseName name;

  /// The name already stands above the words at the left.
  final bool beside;

  static AppFrameName? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppFrameName>();

  @override
  bool updateShouldNotify(AppFrameName old) =>
      name != old.name || beside != old.beside;
}

/// Which place is on screen, for the pages kept alive behind the others.
class AppPlace extends InheritedWidget {
  const AppPlace({super.key, required this.index, required super.child});

  final int index;

  static int? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPlace>()?.index;

  @override
  bool updateShouldNotify(AppPlace old) => index != old.index;
}
