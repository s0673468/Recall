import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../features/review/application/review_controller.dart';
import '../features/review/data/recall_api.dart';
import '../features/review/presentation/widgets/desktop_reading_pane.dart';

/// A bounded study desk that leaves room for both studying and reading.
/// Keep both children mounted after first use, including across rotation.
class DesktopStudyWorkspace extends StatefulWidget {
  final bool enabled;
  final bool nativeAndroid;
  final ReviewController controller;
  final RecallApi api;
  final Widget study;

  const DesktopStudyWorkspace({
    super.key,
    required this.enabled,
    this.nativeAndroid = false,
    required this.controller,
    required this.api,
    required this.study,
  });

  @override
  State<DesktopStudyWorkspace> createState() => _DesktopStudyWorkspaceState();
}

class _DesktopStudyWorkspaceState extends State<DesktopStudyWorkspace> {
  // Main's split thresholds included a 64 dp rail, a 1 dp divider, and
  // two 12 dp margins outside the workspace.
  static const _previousChromeWidth = 89.0;
  static const _minimumStudyWidth = 272.0;

  bool _readingMounted = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      final size = MediaQuery.sizeOf(context);
      final desktop =
          widget.enabled &&
          !widget.nativeAndroid &&
          size.width >= HsLayout.wideFrom;
      final view = View.of(context);
      final safeWidth =
          size.width -
          (view.padding.left + view.padding.right) / view.devicePixelRatio;
      final unfolded =
          size.width > size.height && size.shortestSide >= HsLayout.railFrom;
      final gap = widget.nativeAndroid
          ? HsSpace.titleToContent
          : HsSpace.betweenSections;
      final minimumWindowWidth =
          _previousChromeWidth +
          (widget.nativeAndroid ? 680 * math.max(1.0, scale) + 18 : 1000);
      final minimumReadingWidth = widget.nativeAndroid ? 340.0 : 466.0;
      // Keep main's opening thresholds, then size the panes using the room
      // the current rail and page margins actually leave.
      final panesWidth = constraints.maxWidth - gap;
      final split =
          widget.enabled &&
          scale < 1.6 &&
          (!widget.nativeAndroid || unfolded) &&
          safeWidth >= minimumWindowWidth &&
          panesWidth >= _minimumStudyWidth + minimumReadingWidth;
      // Android does not fetch a second reading library until the companion is
      // first visible. Once used, retain its primer/search/scroll when folded.
      _readingMounted |= widget.enabled && (!widget.nativeAndroid || split);
      final readingWidth = split
          ? math.max(panesWidth / 2, minimumReadingWidth)
          : 0.0;
      return Padding(
        padding: EdgeInsets.symmetric(
          vertical: desktop ? HsSpace.titleToContent : 0,
        ),
        child: Row(
          key: const Key('recall_study_workspace'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              key: const Key('recall_study_column'),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: desktop || split ? 640 : double.infinity,
                    maxHeight: desktop ? 640 : double.infinity,
                  ),
                  child: SizedBox.expand(child: widget.study),
                ),
              ),
            ),
            SizedBox(width: split ? gap : 0),
            if (_readingMounted)
              SizedBox(
                key: const Key('recall_reading_column'),
                width: readingWidth,
                child: Offstage(
                  offstage: !split,
                  child: OverflowBox(
                    minWidth: split ? readingWidth : 380,
                    maxWidth: split ? readingWidth : 380,
                    alignment: Alignment.topLeft,
                    child: FocusScope(
                      canRequestFocus: split,
                      child: DesktopReadingPane(
                        controller: widget.controller,
                        api: widget.api,
                        store: widget.controller.store,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}
