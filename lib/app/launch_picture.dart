import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:house_style/house_style.dart';

import '../theme/ui_tokens.dart';

/// The letter the phone shows while the app starts. The page opens with the
/// same letter and moves it into the name, but the phone's own copy lies on top
/// for a moment longer. Moving before it is gone would hide the start.
class LaunchPicture {
  LaunchPicture() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      known = Future.value();
      _gone.value = true;
      return;
    }
    known = _ask<bool>('fromIcon').then((icon) => _fromIcon = icon ?? true);
    unawaited(_ask<void>('gone').then((_) => _gone.value = true));
  }

  static const channel = MethodChannel('com.german.ankiReview/launch');

  final _gone = ValueNotifier(false);
  bool _fromIcon = true;
  bool _late = false;

  /// Done as soon as the phone has said how the app was opened.
  late final Future<void> known;

  /// Whether to open with the letter: only when he tapped the icon, and only
  /// when nothing else has been on the screen since.
  bool get opens => _fromIcon && !_late;

  /// The start took so long that a page had to be shown without the letter.
  void missed() => _late = true;

  static Future<T?> _ask<T>(String question) async {
    try {
      return await channel.invokeMethod<T>(question);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// The family's way of opening, held still until the phone's letter is gone.
class RecallOpening extends StatelessWidget {
  const RecallOpening({super.key, required this.launch, required this.child});

  /// None when nothing was shown before, as in a test.
  final LaunchPicture? launch;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final opening = HouseOpening(
      name: recallAppName,
      letterScale: launchLetterScale,
      enabled: launch?.opens ?? true,
      child: child,
    );
    final gone = launch?._gone;
    if (gone == null) return opening;
    return ValueListenableBuilder(
      valueListenable: gone,
      builder: (context, gone, child) =>
          TickerMode(enabled: gone || !launch!.opens, child: child!),
      child: opening,
    );
  }
}
