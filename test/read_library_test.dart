import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/core/widgets/book/arriving.dart';
import 'package:health_anki_flutter/features/review/application/read_library.dart';
import 'package:health_anki_flutter/features/review/domain/concept_attribution.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/figure_ink.dart';

ConceptPage _page(String id, String title, {int day = 1}) => ConceptPage(
  nodeId: id,
  title: title,
  bodyHtml: title,
  updatedAt: DateTime.utc(2026, 7, day),
);

ReviewLogEntry _review(String guid, DateTime at) =>
    ReviewLogEntry(guid: guid, at: at, rating: 3);

ReadLibrary _library({
  List<ReviewLogEntry> log = const [],
  Map<String, String> tags = const {},
}) => ReadLibrary(
  reviewLog: log,
  noteTags: tags,
  conceptNodes: const [
    ConceptNodeInfo(nodeId: 'a', title: 'a', module: 'M00 Vectors'),
    ConceptNodeInfo(nodeId: 'b', title: 'b', module: 'M00 Vectors'),
    ConceptNodeInfo(nodeId: 'c', title: 'c', module: 'M01 Learning'),
    ConceptNodeInfo(
      nodeId: 'x',
      title: 'x',
      module: ConceptAttribution.chatModule,
    ),
    ConceptNodeInfo(
      nodeId: 'y',
      title: 'y',
      module: ConceptAttribution.chatModule,
    ),
  ],
  conceptPages: [
    _page('loose', 'A page of its own'),
    _page('x', 'An older chat', day: 2),
    _page('y', 'Newer chat', day: 9),
    _page('c', 'Gradient descent'),
    _page('b', 'Schrödinger and the gradient'),
    _page('a', 'Dot product'),
  ],
);

List<String> _ids(Iterable<ConceptPage> pages) => [
  for (final page in pages) page.nodeId,
];

void main() {
  group('what Read shows', () {
    test('the course in order, then chats newest first, then the rest', () {
      final library = _library();
      expect(library.chapters.map((chapter) => chapter.name), [
        'M00 Vectors',
        'M01 Learning',
        ConceptAttribution.chatModule,
        'Everything else',
      ]);
      final order = ['a', 'b', 'c', 'y', 'x', 'loose'];
      expect(_ids(library.chapters.expand((c) => c.pages)), order);
      // Every explainer ends with the next one, also into the next chapter.
      final all = library.chapters.expand((c) => c.pages).toList();
      for (var i = 0; i < all.length; i++) {
        expect(
          library.after(all[i])?.nodeId,
          i + 1 < all.length ? order[i + 1] : null,
        );
      }
      expect(library.after(_page('gone', 'Gone')), isNull);
    });

    test('lately covers today and the two days before, newest first', () {
      final library = _library(
        log: [
          _review('today', DateTime(2026, 7, 29, 8)),
          _review('yesterday', DateTime(2026, 7, 28, 23, 59)),
          _review('two-days', DateTime(2026, 7, 27, 0, 1)),
          _review('too-old', DateTime(2026, 7, 26, 23, 59)),
          _review('tomorrow', DateTime(2026, 7, 30)),
          _review('no-page', DateTime(2026, 7, 29, 9)),
        ],
        tags: {
          'today': 'node::c',
          'yesterday': 'node::a',
          'two-days': 'node::b node::none',
          'too-old': 'node::x',
          'tomorrow': 'node::y',
          'no-page': 'node::missing',
        },
      );
      final today = DateTime(2026, 7, 29, 12);
      expect(_ids(library.lately(today, const [])), ['c', 'a', 'b']);
      // What he just had on this phone leads, once.
      expect(_ids(library.lately(today, ['loose', 'b', 'missing'])), [
        'loose',
        'b',
        'c',
        'a',
      ]);
      // Left open over midnight.
      expect(_ids(library.lately(DateTime(2026, 7, 30, 1), const [])), [
        'y',
        'c',
        'a',
      ]);
    });

    test('a topic had on several days ranks by its latest review', () {
      final library = _library(
        log: [
          _review('old', DateTime(2026, 7, 27, 9)),
          _review('new', DateTime(2026, 7, 29, 9)),
          _review('mid', DateTime(2026, 7, 28, 9)),
          _review('new', DateTime(2026, 7, 28, 7)),
        ],
        tags: {'old': 'node::a', 'new': 'node::a', 'mid': 'node::b'},
      );
      expect(_ids(library.lately(DateTime(2026, 7, 29, 12), const [])), [
        'a',
        'b',
      ]);
    });

    test('finds by title first, by chapter last, words in any order', () {
      final library = _library();
      expect(_ids(library.find('gradient')), ['c', 'b']);
      expect(_ids(library.find('schrodinger')), ['b']);
      expect(_ids(library.find('gradient schrodinger')), ['b']);
      expect(_ids(library.find('vectors')), ['a', 'b']);
      expect(_ids(library.find('product vectors')), ['a']);
      expect(_ids(library.find('VECTORS   product product')), ['a']);
      expect(_ids(library.find('schrödinger vectors')), ['b']);
      expect(library.find('productm00'), isEmpty);
      expect(library.find('gradient zebra'), isEmpty);
      expect(library.find('  '), isEmpty);
    });
  });

  test('a figure keeps its colours’ names and loses their glare', () {
    for (final vivid in const [
      Color(0xFF00E5FF),
      Color(0xFFFFD400),
      Color(0xFFFF4D4D),
      Color(0xFF39FF14),
    ]) {
      final was = HSLColor.fromColor(vivid);
      final now = HSLColor.fromColor(FigureInk.soften(vivid));
      expect(now.hue, closeTo(was.hue, 2));
      expect(now.saturation, lessThan(was.saturation));
      // Still easy to tell from the dark page.
      expect(
        FigureInk.soften(vivid).computeLuminance(),
        greaterThan(.22),
        reason: '$vivid',
      );
    }
    // White stays white, and what is see-through stays see-through.
    expect(FigureInk.soften(const Color(0xFFFFFFFF)), const Color(0xFFFFFFFF));
    expect(FigureInk.soften(const Color(0x80FF0000)).a, closeTo(.5, .01));
    expect(FigureInk.soften(const Color(0x00000000)).a, 0);
  });

  testWidgets('a long page is whole once its sheet has arrived', (
    tester,
  ) async {
    final lines = [
      for (var i = 0; i < 40; i++) SizedBox(height: 90, child: Text('Line $i')),
    ];
    final page = Scaffold(
      body: SingleChildScrollView(child: Arriving(children: lines)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => page)),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('Line 0', skipOffstage: false), findsOneWidget);
    expect(find.text('Line 39', skipOffstage: false), findsNothing);
    await tester.pumpAndSettle();
    for (var i = 0; i < 40; i++) {
      expect(find.text('Line $i', skipOffstage: false), findsOneWidget);
    }
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    // The room it kept free for the rest is gone.
    expect(scroll.position.maxScrollExtent, 40 * 90 - 600);

    // Without a journey it is whole at once.
    await tester.pumpWidget(MaterialApp(key: UniqueKey(), home: page));
    expect(find.text('Line 39', skipOffstage: false), findsOneWidget);
  });
}
