import 'package:flutter/widgets.dart';

import 'keeps_place.dart';

/// A long page that comes in as a sheet. What shows first is set at once and
/// the rest follows a few lines at a time while the sheet is on its way, so it
/// starts moving the moment he taps. A page that is simply there is whole.
class Arriving extends StatefulWidget {
  const Arriving({super.key, required this.children});

  final List<Widget> children;

  /// Enough lines to fill the tallest phone.
  static const first = 8;
  static const each = 3;

  @override
  State<Arriving> createState() => _ArrivingState();
}

class _ArrivingState extends State<Arriving> {
  /// How many lines are set; null once all of them are.
  int? _set;
  bool _asked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    final route = ModalRoute.of(context);
    if (route == null) return;
    // A new page is first laid out once out of sight, before it sets off.
    if (route.offstage || route.animation?.status == AnimationStatus.forward) {
      _set = Arriving.first;
    }
  }

  @override
  Widget build(BuildContext context) {
    final set = _set;
    if (set == null || set >= widget.children.length) {
      _set = null;
      return KeepsPlace(children: widget.children);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _set == set) setState(() => _set = set + Arriving.each);
    });
    return KeepsPlace(
      children: [
        ...widget.children.take(set),
        // The page goes on, so nothing takes this for its end.
        SizedBox(height: MediaQuery.sizeOf(context).height * 2),
      ],
    );
  }
}
