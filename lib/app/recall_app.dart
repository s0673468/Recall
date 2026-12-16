import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../core/widgets/recall_widget_bridge.dart';
import '../features/auth/presentation/recall_sign_in_screen.dart';
import '../core/widgets/recall_surfaces.dart';
import '../features/review/presentation/widgets/card_image_scope.dart';
import '../features/review/presentation/screens/primer_screen.dart';
import '../navigation/app_shell.dart';
import '../theme/ui_tokens.dart';
import 'recall_dependencies.dart';

typedef RecallDependenciesLoader = Future<RecallDependencies> Function();

class RecallBootstrapApp extends StatefulWidget {
  final RecallDependenciesLoader loader;

  const RecallBootstrapApp({
    super.key,
    this.loader = RecallDependencies.create,
  });

  @override
  State<RecallBootstrapApp> createState() => _RecallBootstrapAppState();
}

class _RecallBootstrapAppState extends State<RecallBootstrapApp> {
  late final Future<RecallDependencies> _future;
  RecallDependencies? _deps;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _future = widget.loader().then((deps) {
      if (_disposed) {
        deps.dispose();
      } else {
        _deps = deps;
      }
      return deps;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _deps?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<RecallDependencies>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return RecallApp(dependencies: snapshot.data!);
        }
        return MaterialApp(
          title: recallAppName,
          debugShowCheckedModeBanner: false,
          theme: buildHouseTheme(),
          scrollBehavior: const AppScrollBehavior(),
          home: snapshot.hasError ? const _StartupError() : const _Loading(),
        );
      },
    );
  }
}

class RecallApp extends StatelessWidget {
  final RecallDependencies dependencies;

  const RecallApp({super.key, required this.dependencies});

  @override
  Widget build(BuildContext context) {
    final controller = dependencies.reviewController;
    final store = controller.store;
    String? owner() => controller.currentUser?.id;
    String? imageOwner() {
      final id = owner();
      return id != null && store.isActiveOwner(id)
          ? store.activeOwnerScope
          : null;
    }

    return ListenableSelector<({String? owner, String? imageOwner})>(
      listenable: controller,
      select: () => (owner: owner(), imageOwner: imageOwner()),
      builder: (context) => MaterialApp(
        // Drop all mounted account data, including pushed primer/settings
        // routes, on a direct account switch.
        key: ValueKey(owner()),
        title: recallAppName,
        debugShowCheckedModeBanner: false,
        theme: buildHouseTheme(),
        scrollBehavior: const AppScrollBehavior(),
        builder: (context, child) => CardImageScope(
          cache: store.cardImages,
          owner: imageOwner(),
          child: dependencies.pageFeedback == null
              ? child!
              : PrimerFeedbackScope(
                  service: dependencies.pageFeedback!,
                  child: child!,
                ),
        ),
        home: _RecallRoot(dependencies: dependencies),
      ),
    );
  }
}

/// Shows the login gate until there's a signed-in user, then the app shell.
class _RecallRoot extends StatefulWidget {
  final RecallDependencies dependencies;
  const _RecallRoot({required this.dependencies});

  @override
  State<_RecallRoot> createState() => _RecallRootState();
}

class _RecallRootState extends State<_RecallRoot> {
  // The owner-keyed MaterialApp remounts this root on every account change.
  late final _signedIn = ValueNotifier(
    widget.dependencies.reviewController.currentUser != null,
  );

  @override
  void dispose() {
    _signedIn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.dependencies.reviewController;
    return RecallWidgetBridge(
      controller: controller,
      child: HouseAuthGate(
        signedIn: _signedIn,
        signedOutBuilder: (_) => KeyboardFocusOutline(
          key: const ValueKey('recall_auth'),
          child: RecallSignInScreen(controller: controller),
        ),
        signedInBuilder: (_) => AppShell(
          key: const ValueKey('recall_shell'),
          controller: controller,
          api: widget.dependencies.api,
          prefs: widget.dependencies.recallPrefs,
          reminder: widget.dependencies.studyReminder,
          foregroundSync: kIsWeb ? widget.dependencies.browserSync?.sync : null,
        ),
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(color: HsColors.canvas),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(recallAppName, style: HsType.pageTitle),
            const SizedBox(height: HsSpace.titleToContent),
            const SizedBox(
              width: HsLayout.touchTarget * 4,
              child: HouseLoadingSkeleton(label: 'Starting Recall'),
            ),
          ],
        ),
      ),
    ),
  );
}

class _StartupError extends StatelessWidget {
  const _StartupError();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(color: HsColors.canvas),
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.all(recallPageMargin(context)),
            child: Center(
              child: SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: const RecallStatePanel(
                    icon: Icons.error_outline,
                    title: 'Recall failed to start',
                    message:
                        'Check your connection and restart Recall. Your offline '
                        'study data has not been cleared.',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
