import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../core/widgets/book/book_layout.dart';
import '../core/widgets/book/book_page.dart';
import '../core/widgets/recall_widget_bridge.dart';
import '../features/auth/presentation/recall_sign_in_screen.dart';
import '../features/review/presentation/widgets/card_image_scope.dart';
import '../features/review/presentation/screens/primer_screen.dart';
import '../features/review/presentation/widgets/try_it.dart';
import '../navigation/app_shell.dart';
import '../theme/recall_palette.dart';
import '../theme/recall_theme.dart';
import '../theme/recall_type.dart';
import '../theme/ui_tokens.dart';
import 'recall_dependencies.dart';

typedef RecallDependenciesLoader = Future<RecallDependencies> Function();

/// Starts Recall and leaves the launch screen up until there is a page to show,
/// so the letter on it becomes the name without a blink in between.
void runRecall([RecallDependenciesLoader loader = RecallDependencies.create]) {
  final binding = WidgetsFlutterBinding.ensureInitialized()..deferFirstFrame();
  final prepared = HouseOpening.prepare();
  var late = false;
  final ready = loader().then((dependencies) async {
    await prepared;
    return dependencies;
  });
  // A start that takes this long, or fails, has its own page to show.
  ready
      .then<void>((_) {}, onError: (_) {})
      .timeout(const Duration(seconds: 3), onTimeout: () => late = true)
      .whenComplete(binding.allowFirstFrame);
  runApp(RecallBootstrapApp(loader: () => ready, opens: () => !late));
}

class RecallBootstrapApp extends StatefulWidget {
  final RecallDependenciesLoader loader;

  /// Whether the page may still open with the letter, asked once it is ready.
  final ValueGetter<bool>? opens;

  const RecallBootstrapApp({
    super.key,
    this.loader = RecallDependencies.create,
    this.opens,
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
          return RecallApp(
            dependencies: snapshot.data!,
            opens: widget.opens?.call() ?? true,
          );
        }
        return MaterialApp(
          title: recallAppName,
          debugShowCheckedModeBanner: false,
          theme: buildRecallTheme(RecallPalette.night),
          scrollBehavior: const RecallScroll(),
          home: snapshot.hasError ? const _StartupError() : const _Loading(),
        );
      },
    );
  }
}

class RecallApp extends StatelessWidget {
  final RecallDependencies dependencies;
  final bool opens;

  const RecallApp({super.key, required this.dependencies, this.opens = true});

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
        theme: buildRecallTheme(RecallPalette.night),
        scrollBehavior: const RecallScroll(),
        builder: (context, child) => HouseOpening(
          name: recallAppName,
          enabled: opens,
          child: CardImageScope(
            cache: store.cardImages,
            owner: imageOwner(),
            child: PracticeScope(
              controller: controller,
              api: dependencies.api,
              child: dependencies.pageFeedback == null
                  ? child!
                  : PrimerFeedbackScope(
                      service: dependencies.pageFeedback!,
                      child: child!,
                    ),
            ),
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

/// The moment before the book opens: the bare page, so the first card simply
/// appears on it.
class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Starting Recall',
    child: ColoredBox(
      color: context.palette.page,
      child: const SizedBox.expand(),
    ),
  );
}

class _StartupError extends StatelessWidget {
  const _StartupError();

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final margin = BookLayout.margin(context);
    return Scaffold(
      backgroundColor: palette.page,
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.fromLTRB(margin, 72, margin, 40),
          children: [
            BookStatement('Recall couldn’t start.'),
            const SizedBox(height: 28),
            Text(
              'Close it and open it again. Everything you studied offline is '
              'still on this device.',
              style: BookLayout.reading(context, RecallType.note(palette)),
            ),
          ],
        ),
      ),
    );
  }
}
