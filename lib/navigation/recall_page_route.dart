import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

/// Builds the host platform's expected push/pop transition.
Route<T> buildRecallPageRoute<T>({
  required bool nativeIos,
  required WidgetBuilder builder,
  bool keyboardOutline = true,
}) => nativeIos
    ? CupertinoPageRoute<T>(builder: builder)
    : MaterialPageRoute<T>(
        builder: keyboardOutline
            ? (context) => KeyboardFocusOutline(child: builder(context))
            : builder,
      );
