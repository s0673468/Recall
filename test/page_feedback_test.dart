import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:health_anki_flutter/core/widgets/book/book_page.dart';
import 'package:health_anki_flutter/features/review/application/page_feedback_service.dart';
import 'package:health_anki_flutter/features/review/data/page_feedback_api.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';

class _Server implements PageFeedbackApi {
  final rows = <(String, String), String?>{};
  final writes = <(String, String, String?)>[];
  int reads = 0;
  bool missing = false;
  Completer<String?>? stalled;
  Completer<String?>? pendingRead;
  Object? failure;

  @override
  SupabaseClient get client => throw UnsupportedError('Fixture only');

  @override
  Future<String?> read(String owner, String node) async {
    reads++;
    if (missing) {
      throw const PostgrestException(message: 'missing', code: '404');
    }
    if (pendingRead case final read?) return read.future;
    return rows[(owner, node)];
  }

  @override
  Future<String?> save(String owner, String node, String? reason) async {
    writes.add((owner, node, reason));
    if (failure case final error?) throw error;
    final response = stalled;
    return rows[(owner, node)] = response == null
        ? reason
        : await response.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final output = Platform.environment['RECALL_PAGE_CAPTURE'];
  setUpAll(() async {
    if (output == null) return;
    await (FontLoader('packages/house_style/${HsType.family}')
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-Regular.ttf'),
          )
          ..addFont(
            rootBundle.load('packages/house_style/fonts/DMSans-SemiBold.ttf'),
          ))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  late PageFeedbackService service;
  late _Server server;
  late StreamController<bool> network;
  late StreamController<String?> auth;
  String? owner;

  void switchTo(String? value) => auth.add(owner = value);

  setUp(() {
    owner = 'one';
    server = _Server();
    network = StreamController<bool>(sync: true);
    auth = StreamController<String?>(sync: true);
  });
  tearDown(() async {
    service.dispose();
    await network.close();
    await auth.close();
  });

  const screen = Key('screen');
  Future<void> show(
    WidgetTester tester, {
    bool online = true,
    double scale = 1,
    bool reopen = false,
  }) async {
    if (!reopen) {
      service = PageFeedbackService(
        api: server,
        currentOwner: () => owner,
        owners: auth.stream,
        connectivity: network.stream,
      );
    }
    network.add(online);
    tester.view.physicalSize = Size(scale == 1 ? 360 : 320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildHouseTheme(),
        home: MediaQuery(
          data: MediaQueryData(
            textScaler: TextScaler.linear(scale),
            size: tester.view.physicalSize,
          ),
          child: PrimerFeedbackScope(
            service: service,
            child: RepaintBoundary(
              key: screen,
              child: PrimerScreen(
                page: ConceptPage(
                  nodeId: 'a',
                  title: 'Invented topic',
                  bodyHtml: '',
                  updatedAt: DateTime.utc(2026),
                ),
                conceptNodes: const [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(String state) async {
    if (output == null) return;
    await expectLater(
      find.byKey(screen),
      matchesGoldenFile(Uri.file('$output/phone-online-$state.png')),
    );
  }

  void controls(WidgetTester tester, bool enabled, {String flag = 'Flag'}) {
    for (final label in ['Helpful', flag]) {
      final word = find.widgetWithText(BookWord, label);
      expect(tester.widget<BookWord>(word).onTap != null, enabled);
      // Said to a screen reader too, not only shown.
      expect(
        tester.getSemantics(word).flagsCollection.isEnabled,
        enabled ? Tristate.isTrue : Tristate.isFalse,
        reason: label,
      );
    }
    expect(find.text('Check feedback again'), findsNothing);
  }

  Future<void> tap(WidgetTester tester, String label) async {
    // With large text the choices can open behind the key at the foot.
    await tester.ensureVisible(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'stalled POST stays exclusive past the UI deadline and across reopening',
    (tester) async {
      await show(tester);
      final first = server.stalled = Completer<String?>();
      await tap(tester, 'Helpful');
      await tester.pump(const Duration(minutes: 2));
      controls(tester, false);
      await tap(tester, 'Helpful');
      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester, reopen: true);
      controls(tester, false);
      await tap(tester, 'Flag');
      await service.choose('a', 'too_long');
      expect(server.writes, [('one', 'a', 'helpful')]);
      expect(server.reads, 1);
      first.complete('wrong');
      await tester.pumpAndSettle();
      controls(tester, true, flag: 'Wrong');
      expect(service.reason('a'), server.rows[('one', 'a')]);
      server.stalled = null;
      await tap(tester, 'Wrong');
      expect(server.writes.last, ('one', 'a', null));
      expect(server.rows[('one', 'a')], isNull);
      controls(tester, true);
    },
  );

  testWidgets(
    'rapid taps before repaint send only once and other pages stay independent',
    (tester) async {
      await show(tester);
      service.open('b');
      await tester.pump();
      final first = server.stalled = Completer<String?>();
      await tester.tap(find.text('Helpful'));
      await tester.tap(find.text('Helpful'));
      server.stalled = null;
      await service.choose('b', 'confusing');
      expect(server.writes, [
        ('one', 'a', 'helpful'),
        ('one', 'b', 'confusing'),
      ]);
      first.complete('helpful');
      await tester.pumpAndSettle();
      expect(service.reason('a'), 'helpful');
      expect(service.reason('b'), 'confusing');
      service.close('b');
    },
  );

  testWidgets('offline controls stay visible and reconnect only reads', (
    tester,
  ) async {
    await show(tester, online: false);
    controls(tester, false);
    await capture('disabled');
    await tap(tester, 'Helpful');
    expect(server.reads, 0);
    network.add(true);
    await tester.pumpAndSettle();
    controls(tester, true);
    await capture('enabled');
    network.add(false);
    await tester.pumpAndSettle();
    controls(tester, false);
    await tap(tester, 'Flag');
    network.add(true);
    await tester.pumpAndSettle();
    expect(server.reads, 2);
    expect(server.writes, isEmpty);
  });

  testWidgets('missing table leaves only the two disabled actions', (
    tester,
  ) async {
    server.missing = true;
    await show(tester);
    controls(tester, false);
    await tap(tester, 'Helpful');
    expect(server.writes, isEmpty);
    expect(
      find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .whereType<String>()
          .toSet(), // the title is also in the head, once it scrolls away
      {'Invented topic', 'Helpful', 'Flag'},
    );
  });

  testWidgets('failure keeps the receipt and a revoked table disables edits', (
    tester,
  ) async {
    server.rows[('one', 'a')] = 'confusing';
    await show(tester);
    server.failure = StateError('refused');
    await tap(tester, 'Helpful');
    controls(tester, true, flag: 'Confusing');
    server.failure = const PostgrestException(
      message: 'revoked',
      code: '42501',
    );
    await tap(tester, 'Confusing');
    controls(tester, false, flag: 'Confusing');
    expect(service.reason('a'), 'confusing');
  });

  testWidgets('sign-out clears the selection and ignores a late success', (
    tester,
  ) async {
    server.rows[('one', 'a')] = 'wrong';
    await show(tester);
    final first = server.stalled = Completer<String?>();
    await tap(tester, 'Helpful');
    switchTo(null);
    await tester.pumpAndSettle();
    controls(tester, false);
    first.complete('too_long');
    await tester.pumpAndSettle();
    controls(tester, false);
    expect(service.reason('a'), isNull);
    expect(find.text('Too long'), findsNothing);
    await tap(tester, 'Helpful');
    expect(server.writes, hasLength(1));
  });

  testWidgets(
    'switching accounts during a save reads only the new account once settled',
    (tester) async {
      server.rows[('two', 'a')] = 'confusing';
      await show(tester);
      final first = server.stalled = Completer<String?>();
      await tap(tester, 'Helpful');
      switchTo('two');
      await tester.pumpAndSettle();
      controls(tester, false);
      first.complete('wrong');
      await tester.pumpAndSettle();
      controls(tester, true, flag: 'Confusing');
      expect(find.text('Wrong'), findsNothing);
      server.stalled = null;
      await tap(tester, 'Confusing');
      expect(server.rows[('one', 'a')], 'wrong');
      expect(server.rows[('two', 'a')], isNull);
    },
  );

  testWidgets('an old read cannot replace another account’s receipt', (
    tester,
  ) async {
    final first = server.pendingRead = Completer<String?>();
    await show(tester);
    controls(tester, false);
    server.pendingRead = null;
    server.rows[('two', 'a')] = 'too_long';
    switchTo('two');
    await tester.pumpAndSettle();
    first.complete('wrong');
    await tester.pumpAndSettle();
    controls(tester, true, flag: 'Too long');
  });

  testWidgets('feedback follows the last paragraph, not the title', (
    tester,
  ) async {
    service = PageFeedbackService(
      api: server,
      currentOwner: () => owner,
      owners: auth.stream,
      connectivity: network.stream,
    );
    network.add(true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHouseTheme(),
        home: PrimerFeedbackScope(
          service: service,
          child: PrimerScreen(
            page: ConceptPage(
              nodeId: 'a',
              title: 'Invented topic',
              bodyHtml:
                  'Invented first paragraph.<br><br>Invented last paragraph.',
              updatedAt: DateTime.utc(2026),
            ),
            conceptNodes: const [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final last = tester.getBottomLeft(find.textContaining('last paragraph')).dy;
    expect(tester.getTopLeft(find.text('Helpful')).dy, greaterThan(last));
    expect(tester.getTopLeft(find.text('Flag')).dy, greaterThan(last));
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('explainer choices toggle and wrap at $scale', (tester) async {
      await show(tester, scale: scale);
      for (final label in ['Helpful', 'Confusing', 'Wrong', 'Too long']) {
        if (label != 'Helpful') {
          await tap(tester, 'Flag');
          if (label == 'Confusing') await capture('options-$scale');
        }
        await tap(tester, label);
        expect(service.reason('a'), label.toLowerCase().replaceAll(' ', '_'));
        if (label == 'Wrong') await capture('selected-$scale');
        await tap(tester, label);
        expect(service.reason('a'), isNull);
      }
    });
  }
}
