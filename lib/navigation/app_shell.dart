import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import '../core/diagnostics/operational_diagnostics.dart';
import '../core/platform/recall_platform.dart';
import '../features/review/application/review_controller.dart';
import '../features/reminders/application/study_reminder_controller.dart';
import '../features/review/data/recall_api.dart';
import '../features/review/presentation/screens/card_search_screen.dart';
import '../features/review/presentation/screens/decks_screen.dart';
import '../features/review/presentation/screens/read_screen.dart';
import '../features/review/presentation/screens/stats_screen.dart';
import '../features/review/presentation/screens/study_screen.dart';
import '../features/settings/application/recall_prefs_controller.dart';
import '../features/settings/presentation/screens/settings_screen.dart';
import '../theme/ui_tokens.dart';
import 'recall_deep_links.dart';
import 'recall_page_route.dart';
import 'desktop_study_workspace.dart';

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
  final _decksKey = GlobalKey<DecksScreenState>();
  final _statsKey = GlobalKey<StatsScreenState>();
  final _readKey = GlobalKey<ReadScreenState>();
  int _index = 0;
  late final bool _nativeIos = widget.nativeIos ?? recallRunsAsNativeIos();
  late final bool _nativeAndroid =
      widget.nativeAndroid ?? recallRunsAsNativeAndroid();
  late final bool _isWeb = widget.isWeb ?? kIsWeb;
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

  void _openCardSearch() {
    final controller = widget.controller;
    final ownerId = controller.currentUser?.id;
    if (ownerId == null) return;
    Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: _nativeIos,
        keyboardOutline: false,
        builder: (_) =>
            CardSearchScreen(controller: controller, ownerId: ownerId),
      ),
    );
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

  late final List<Widget> _pages = [
    DesktopStudyWorkspace(
      enabled: _isWeb || _nativeAndroid,
      nativeAndroid: _nativeAndroid,
      controller: widget.controller,
      api: widget.api,
      study: StudyScreen(
        controller: widget.controller,
        api: widget.api,
        store: widget.controller.store,
        onOpenSettings: _openSettings,
        nativeIos: _nativeIos,
      ),
    ),
    DecksScreen(
      onSearchCards: _openCardSearch,
      onOpenSettings: _openSettings,
      key: _decksKey,
      store: widget.controller.store,
      controller: widget.controller,
      api: widget.api,
      prefs: widget.controller.prefs,
      onStudyDeck: (deckId) {
        widget.controller.selectDeck(deckId);
        _selectIndex(0);
      },
    ),
    StatsScreen(
      key: _statsKey,
      api: widget.api,
      controller: widget.controller,
      onOpenSettings: _openSettings,
    ),
    ReadScreen(
      key: _readKey,
      api: widget.api,
      store: widget.controller.store,
      onOpenSettings: _openSettings,
    ),
  ];

  void _selectIndex(int index) {
    if (index == _index) {
      return;
    }
    if (index == 1) {
      _reloadQuietly(_decksKey.currentState?.reload(), 'Reload decks');
    } else if (index == 2) {
      _reloadQuietly(_statsKey.currentState?.reload(), 'Reload stats');
    } else if (index == 3) {
      _reloadQuietly(_readKey.currentState?.reload(), 'Reload reading');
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

  bool get _busy {
    final state = widget.controller.state;
    return state.loading || state.authSubmitting;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _selectIndex(0);
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        key: const Key('recall_system_bars'),
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarContrastEnforced: false,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
        // The shell only reflects the busy bar. Tabs listen for themselves,
        // so ordinary controller ticks do not rebuild the scaffold.
        child: ListenableSelector<bool>(
          listenable: widget.controller,
          select: () => _busy,
          builder: (context) => HouseScaffold(
            destinations: _destinations,
            selectedIndex: _index,
            onDestinationSelected: _selectIndex,
            railLeading: const _RecallRailName(),
            settings: const HouseDestination(
              icon: Icons.settings_outlined,
              selectedIcon: Icons.settings,
              label: 'Settings',
            ),
            onSettings: _openSettings,
            body: Material(
              key: const Key('recall_flat_canvas'),
              color: HsColors.canvas,
              child: Column(
                children: [
                  SizedBox(
                    height: HsProgress.height,
                    child: _busy
                        ? const LinearProgressIndicator(
                            key: ValueKey('recall_shell_busy'),
                            minHeight: HsProgress.height,
                          )
                        : null,
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: (_isWeb || _nativeAndroid) && _index == 0
                              ? recallStudyWorkspaceWidth
                              : recallPageWidth,
                        ),
                        child: SmoothIndexedStack(
                          index: _index,
                          children: _pages,
                        ),
                      ),
                    ),
                  ),
                ],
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

const _destinations = [
  HouseDestination(
    icon: Icons.style_outlined,
    selectedIcon: Icons.style,
    label: 'Study',
  ),
  HouseDestination(
    icon: Icons.folder_outlined,
    selectedIcon: Icons.folder,
    label: 'Decks',
  ),
  HouseDestination(
    icon: Icons.bar_chart_outlined,
    selectedIcon: Icons.bar_chart,
    label: 'Stats',
  ),
  HouseDestination(
    icon: Icons.menu_book_outlined,
    selectedIcon: Icons.menu_book,
    label: 'Read',
  ),
];

class _RecallRailName extends StatelessWidget {
  const _RecallRailName();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final painter = TextPainter(
        text: const TextSpan(text: recallAppName, style: HsType.section),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final fits = painter.width <= constraints.maxWidth;
      painter.dispose();
      return Text(
        fits ? recallAppName : 'R.',
        key: const Key('recall_rail_name'),
        semanticsLabel: recallAppName,
        textAlign: TextAlign.center,
        maxLines: 1,
        style: HsType.section,
      );
    },
  );
}
