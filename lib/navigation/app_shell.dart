import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:house_style/house_style.dart';

import '../core/diagnostics/operational_diagnostics.dart';
import '../core/platform/recall_platform.dart';
import '../core/widgets/book/book_layout.dart';
import '../core/widgets/book/book_sheet.dart';
import '../core/widgets/frame/app_places.dart';
import '../features/review/application/review_controller.dart';
import '../features/reminders/application/study_reminder_controller.dart';
import '../features/review/data/recall_api.dart';
import '../features/review/presentation/screens/decks_screen.dart';
import '../features/review/presentation/screens/read_screen.dart';
import '../features/review/presentation/screens/stats_screen.dart';
import '../features/review/presentation/screens/study_screen.dart';
import '../features/review/presentation/widgets/recall_head.dart';
import '../features/settings/application/recall_prefs_controller.dart';
import '../features/settings/presentation/screens/settings_screen.dart';
import '../theme/recall_palette.dart';
import '../theme/recall_theme.dart';
import 'recall_deep_links.dart';
import 'recall_page_route.dart';

export 'recall_page_route.dart' show buildRecallPageRoute;

class AppShell extends StatefulWidget {
  final ReviewController controller;
  final RecallApi api;
  final RecallPrefsController prefs;
  final StudyReminderController? reminder;
  final RecallLinkSource? linkSource;
  final bool? nativeIos;
  final bool? nativeAndroid;
  final bool? isWeb;
  final Future<void> Function()? foregroundSync;
  final OperationalEventRecorder diagnostics;

  AppShell({
    super.key,
    required this.controller,
    required this.api,
    required this.prefs,
    this.reminder,
    this.linkSource,
    this.nativeIos,
    this.nativeAndroid,
    this.isWeb,
    this.foregroundSync,
    OperationalEventRecorder? diagnostics,
  }) : diagnostics = diagnostics ?? RecallDiagnostics.instance;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  final _statsKey = GlobalKey<StatsScreenState>();
  final _readKey = GlobalKey<ReadScreenState>();
  int _index = 0;
  late final bool _nativeIos = widget.nativeIos ?? recallRunsAsNativeIos();
  late final bool _nativeAndroid =
      widget.nativeAndroid ?? recallRunsAsNativeAndroid();
  late final RecallDeepLinkController _deepLinks;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_reconcileStudyReminder);
    _deepLinks = RecallDeepLinkController(
      source: widget.linkSource,
      onDestination: (destination) {
        if (destination == RecallDestination.study) _selectIndex(0);
      },
    );
    unawaited(_deepLinks.start());
    _reconcileStudyReminder();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_reconcileStudyReminder);
    WidgetsBinding.instance.removeObserver(this);
    _deepLinks.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.controller.refreshRatingPreview();
      // Drain durable writes and refresh stale aggregate state when no card is
      // active. An in-progress study card is never displaced on foreground.
      unawaited(_resumeAndReconcileStudyReminder());
    }
  }

  Future<void> _resumeAndReconcileStudyReminder() async {
    final foregroundSync = widget.foregroundSync;
    if (foregroundSync != null) {
      await foregroundSync();
    } else {
      await runRecallForegroundSync(
        diagnostics: widget.diagnostics,
        syncPending: () => widget.controller.syncPending(preserveUndo: true),
        refreshIfIdle: widget.controller.refreshIfIdle,
      );
    }
    _reconcileStudyReminder(force: true);
  }

  void _reconcileStudyReminder({bool force = false}) {
    final reminder = widget.reminder;
    final controller = widget.controller;
    final ownerId = controller.currentUser?.id;
    if (reminder == null || ownerId == null) return;
    final localOwner = controller.store.isActiveOwner(ownerId);
    final state = controller.state;
    reminder
        .reconcile(
          ownerId: ownerId,
          dueCount: localOwner ? state.globalDueCount : null,
          dueCountUpdatedAt: localOwner ? state.globalDueUpdatedAt : null,
          lastReviewedAt: localOwner ? state.lastReviewedAt : null,
          reviewActivityKnown: localOwner && state.reviewActivityKnown,
          force: force,
        )
        .ignore();
  }

  void _openSettings() {
    final ownerId = widget.controller.currentUser?.id;
    if (ownerId == null) return;
    Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: _nativeIos,
        builder: (_) => SettingsScreen(
          ownerId: ownerId,
          prefs: widget.prefs,
          controller: widget.controller,
          reminder: _nativeIos || _nativeAndroid ? widget.reminder : null,
          nativeIos: _nativeIos,
        ),
      ),
    );
  }

  void _openDecks() {
    Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: _nativeIos,
        builder: (route) => DecksScreen(
          store: widget.controller.store,
          controller: widget.controller,
          api: widget.api,
          prefs: widget.controller.prefs,
          onStudyDeck: (deckId) {
            widget.controller.selectDeck(deckId);
            Navigator.of(route).pop();
            _selectIndex(0);
          },
        ),
      ),
    );
  }

  Future<void> _showPlaceMenu() async {
    final choice = await showBookSheet(
      context,
      groups: const [
        [(value: 'settings', label: 'Settings')],
      ],
    );
    if (mounted && choice == 'settings') _openSettings();
  }

  Widget _place(Widget page) => Column(
    children: [
      RecallHead(controller: widget.controller, onMenu: _showPlaceMenu),
      Expanded(child: BookBody(child: page)),
    ],
  );

  late final List<Widget> _pages = [
    StudyScreen(
      controller: widget.controller,
      api: widget.api,
      store: widget.controller.store,
      onOpenSettings: _openSettings,
      onChooseDeck: _openDecks,
      nativeIos: _nativeIos,
    ),
    _place(
      ReadScreen(
        key: _readKey,
        api: widget.api,
        store: widget.controller.store,
        controller: widget.controller,
        clock: widget.controller.clock,
      ),
    ),
    _place(
      StatsScreen(
        key: _statsKey,
        api: widget.api,
        controller: widget.controller,
        clock: widget.controller.clock,
      ),
    ),
  ];

  void _selectIndex(int index) {
    if (index == _index) {
      return;
    }
    if (index == 1) {
      _reloadQuietly(_readKey.currentState?.reload(), 'Reload reading');
    } else if (index == 2) {
      _reloadQuietly(_statsKey.currentState?.reload(), 'Reload stats');
    }
    setState(() => _index = index);
  }

  void _reloadQuietly(Future<void>? reloadFuture, String context) {
    reloadFuture?.catchError((Object error, StackTrace stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'recall navigation',
          context: ErrorDescription(context),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _selectIndex(0);
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        key: const Key('recall_system_bars'),
        value: recallSystemBars,
        child: Scaffold(
          backgroundColor: palette.page,
          resizeToAvoidBottomInset: false,
          body: KeyboardFocusOutline(
            child: AppFrame(
              labels: const ['Study', 'Read', 'Stats'],
              index: _index,
              onSelect: _selectIndex,
              child: SmoothIndexedStack(
                key: const Key('recall_places'),
                index: _index,
                duration: Duration.zero,
                children: _pages,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

@visibleForTesting
Future<void> runRecallForegroundSync({
  required OperationalEventRecorder diagnostics,
  required Future<void> Function() syncPending,
  required Future<void> Function() refreshIfIdle,
}) async {
  try {
    await Future.wait<void>([syncPending(), refreshIfIdle()]);
  } catch (_) {
    await diagnostics.record(
      level: OperationalLevel.error,
      component: OperationalComponent.foregroundSync,
      operation: OperationalOperation.syncPending,
      outcome: OperationalOutcome.failed,
      causeCode: OperationalCauseCode.foregroundSyncFailed,
      retryable: true,
    );
  }
}
