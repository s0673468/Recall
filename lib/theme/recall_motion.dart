import 'package:flutter/animation.dart';

/// Fast start, long soft landing. One curve and three lengths for everything
/// that moves; `HouseMotion` turns them off when motion is reduced.
abstract final class RecallMotion {
  static const touch = Duration(milliseconds: 120);
  static const change = Duration(milliseconds: 220);
  static const open = Duration(milliseconds: 320);
  static const curve = Cubic(.16, 1, .3, 1);
}
