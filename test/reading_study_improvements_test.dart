import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show Rating;
import 'package:house_style/house_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/domain/card_back.dart';
import 'package:health_anki_flutter/features/review/domain/concept_attribution.dart';
import 'package:health_anki_flutter/features/review/domain/primer_layout.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

ConceptPage page(String id, {String body = 'Synthetic explanation'}) =>
    ConceptPage(
      nodeId: id,
      title: 'Synthetic $id',
      bodyHtml: body,
      updatedAt: DateTime.utc(2026, 11, 1),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('reading sections', () {
    test('unknown, misspelled and non-leading labels stay ordinary text', () {
      for (final paragraph in [
        '<b>Unknown.</b> Text',
        '<b>In shorts.</b> Text',
        'Before <b>In short.</b> Text',
        '<i><b>In short.</b></i> Text',
      ]) {
        expect(primerSectionOpening(paragraph), isNull, reason: paragraph);
      }
    });

    test(
      'recognizes every agreed label and straight, curly and entity apostrophes',
      () {
        for (final label in [
          'In short.',
          'Picture it.',
          'How it works.',
          'The formula.',
          'Worked example.',
          'Compare.',
          'Watch out.',
          "Where you'll meet it.",
          'Where you’ll meet it.',
          'Where you&rsquo;ll meet it.',
          'Where you&#39;ll meet it.',
          'Where you&#x2019;ll meet it.',
        ]) {
          final opening = primerSectionOpening(
            '  <b>$label</b> Remaining <i>text</i>',
          );
          expect(opening, isNotNull, reason: label);
          expect(opening!.html, 'Remaining <i>text</i>');
          expect(opening.heading.endsWith('.'), isFalse);
        }
      },
    );

    test('old pages and exactly one label keep the original body', () {
      for (final body in [
        'Old <b>lead</b> text<br><br>End',
        '<b>In short.</b> One<br><br>Plain',
      ]) {
        final blocks = layoutPrimerBody(body, [], sections: true);
        expect(blocks, hasLength(1));
        expect((blocks.single as PrimerTextBlock).html, body);
        expect((blocks.single as PrimerTextBlock).heading, isNull);
      }
    });

    test(
      'repeated labels have separate paragraph identities; figures keep their slots',
      () {
        final blocks = layoutPrimerBody(
          '<b>In short.</b> First<br><br><b>In short.</b> Second<br><br>Continuation',
          [const ConceptExtraFigure(svg: '<svg/>', afterParagraph: 1)],
          sections: true,
        );
        expect(blocks, hasLength(3));
        expect((blocks[0] as PrimerTextBlock).paragraphNumber, 1);
        expect((blocks[0] as PrimerTextBlock).html, 'First');
        expect(blocks[1], isA<PrimerFigureBlock>());
        expect((blocks[2] as PrimerTextBlock).paragraphNumber, 2);
        expect(
          (blocks[2] as PrimerTextBlock).html,
          'Second<br><br>Continuation',
        );
      },
    );

    Finder headings() => find.descendant(
      of: find.byType(PrimerContent),
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.header == true,
      ),
    );

    testWidgets(
      'every section keeps a spoken heading and the end can be reached',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildHouseTheme(),
            home: PrimerScreen(
              page: page(
                'sections',
                body:
                    '<b>In short.</b> The gist<br><br>'
                    '<b>Watch out.</b> ${'Long synthetic paragraph. ' * 100}'
                    '<br><br><b>In short.</b> Final paragraph',
              ),
              conceptNodes: const [],
            ),
          ),
        );
        await tester.pumpAndSettle();
        // The title, then each section; the opening line needs no heading.
        expect(headings(), findsNWidgets(3));
        for (final (index, words) in [
          'Synthetic sections',
          'Watch out',
          'In short',
        ].indexed) {
          final heading = tester.getSemantics(headings().at(index));
          expect(heading.label, words);
          expect(heading.flagsCollection.isHeader, isTrue);
        }
        expect(find.text('Final paragraph').hitTestable(), findsNothing);
        await tester.scrollUntilVisible(find.text('Final paragraph'), 400);
        await tester.pumpAndSettle();
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(scroll.position.pixels, greaterThan(0));
        expect(find.text('Final paragraph').hitTestable(), findsOneWidget);
        semantics.dispose();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('single-label page has no extracted heading', (tester) async {
      const body = '<b>In short.</b> Legacy text';
      await tester.pumpWidget(
        MaterialApp(
          home: PrimerScreen(
            page: page('one', body: body),
            conceptNodes: const [],
          ),
        ),
      );
      // Only the title.
      expect(headings(), findsOneWidget);
      expect(tester.widget<CardFace>(find.byType(CardFace)).html, body);
    });
  });

  group('reading link resolution', () {
    final node = page('node');
    final chat = page('chat-example');
    test('missing page rows and node::none do not produce a link', () {
      expect(
        ConceptAttribution.readingPages('node::missing node::none', [node]),
        isEmpty,
      );
    });
    test('explicit page-only card resolves to its chat page', () {
      expect(
        ConceptAttribution.readingPages('page::chat-example', [node, chat]),
        [chat],
      );
    });
    test(
      'node pages lead explicit pages, deduplicated across both tag forms',
      () {
        expect(
          ConceptAttribution.readingPages(
            'page::chat-example page::node node::node node::node page::chat-example',
            [chat, node],
          ),
          [node, chat],
        );
        expect(ConceptAttribution.nodeTags('page::chat-example node::node'), [
          'node',
        ]);
      },
    );
  });

  Future<({ReviewController controller, FakeRecallApi api})> study(
    WidgetTester tester, {
    String tags = 'page::chat-example',
    List<ConceptPage>? pages,
    String back = '<b>Answer</b><br><i>Hook:</i> Anchor',
    bool maths = false,
    Size size = const Size(360, 800),
    bool revealed = true,
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = FakeRecallApi([
      testCard(tags: tags, back: back, hasLatex: maths),
    ])..conceptPages = pages ?? [page('chat-example')];
    final controller = ReviewController(
      api: api,
      engine: FsrsEngine(),
      store: LocalReviewStore(),
      clock: () => DateTime.utc(2026, 11, 1, 12),
    );
    addTearDown(controller.dispose);
    await controller.load();
    if (revealed) controller.flip();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHouseTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: StudyScreen(controller: controller, api: api, nativeIos: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (controller: controller, api: api);
  }

  final links = find.textContaining('Read: ');

  for (final (width, wayBack) in [
    (360.0, 'Back to the card'),
    (1200.0, 'Close'),
  ]) {
    testWidgets(
      'reading returns to revealed card without rating at width $width',
      (tester) async {
        final (:controller, :api) = await study(
          tester,
          size: Size(width, 800),
          revealed: false,
        );
        final action = find.text('Read: Synthetic chat-example');
        expect(links, findsNothing);
        controller.flip();
        await tester.pumpAndSettle();
        final state = controller.state;
        await tester.ensureVisible(action);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.byType(PrimerContent), findsOneWidget);
        expect(find.text('Synthetic explanation'), findsOneWidget);
        // A page of its own on a phone, the facing page where there is one.
        final facing = width > 1000;
        expect(
          find.byType(PrimerScreen),
          facing ? findsNothing : findsOneWidget,
        );
        expect(
          studyKey('Good').hitTestable(),
          facing ? findsOneWidget : findsNothing,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        // Beside the card the rating keys are in sight, so 3 is Good there.
        if (!facing) await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
        await tester.pumpAndSettle();
        await tester.tap(find.text(wayBack));
        await tester.pumpAndSettle();
        expect(find.byType(PrimerContent), findsNothing);
        expect(controller.state, same(state));
        expect(controller.state.current?.id, 1);
        expect(controller.state.showBack, isTrue);
        expect(controller.state.reviewedThisSession, 0);
        expect(await controller.store.outbox(), isEmpty);
        expect(api.applied, isEmpty);
        expect(api.conceptPageReads, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('with the page beside it the card can still be rated, once', (
    tester,
  ) async {
    final (:controller, :api) = await study(
      tester,
      size: const Size(1200, 800),
    );
    await tester.tap(links);
    await tester.pumpAndSettle();
    expect(find.byType(PrimerContent), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.pumpAndSettle();
    expect(find.byType(PrimerContent), findsNothing);
    expect(controller.state.reviewedThisSession, 1);
    expect(api.applied.single['card_id'], 1);
    expect(api.applied.single['rating'], Rating.good.value);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('several pages each get a line; reading leaves session intact', (
    tester,
  ) async {
    final (:controller, :api) = await study(
      tester,
      tags: 'page::chat-example node::node',
      pages: [page('chat-example'), page('node')],
    );
    final state = controller.state;
    expect(tester.widgetList<Text>(links).map((line) => line.data), [
      'Read: ${page('node').title}',
      'Read: ${page('chat-example').title}',
    ]);
    for (final id in ['node', 'chat-example']) {
      final action = find.text('Read: ${page(id).title}');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(
        tester.widget<PrimerScreen>(find.byType(PrimerScreen)).page.nodeId,
        id,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PrimerScreen), findsNothing);
      expect(controller.state, same(state));
    }
    expect(await controller.store.outbox(), isEmpty);
    expect(api.applied, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (width, scale) in [(360.0, 1.0), (320.0, 2.0)]) {
    testWidgets(
      'the reading line lines up with the answer text at ${width}dp ${scale}x',
      (tester) async {
        await study(
          tester,
          back: 'Plain synthetic answer',
          size: Size(width, 800),
          scale: scale,
        );
        await tester.ensureVisible(links);
        await tester.pumpAndSettle();
        final answer = find.byWidgetPredicate(
          (widget) =>
              widget is CardFace && widget.html == 'Plain synthetic answer',
        );
        expect(
          tester.getTopLeft(links).dx,
          moreOrLessEquals(tester.getTopLeft(answer).dx, epsilon: 0.5),
        );
        final action = tester.getSize(
          find.ancestor(of: links, matching: find.byType(InkWell)),
        );
        expect(action.height, greaterThanOrEqualTo(48));
        expect(action.width, greaterThanOrEqualTo(48));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('card with node tag but no page row has no action', (
    tester,
  ) async {
    await study(tester, tags: 'node::missing');
    expect(studyKey('Good'), findsOneWidget);
    expect(links, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  group('answer and anchor', () {
    test(
      'legacy backs, unbold first lines, lists and nested breaks stay whole',
      () {
        for (final back in [
          '<b>Answer</b>',
          'Answer<br>Anchor',
          '<b>Part</b> rest<br>Anchor',
          '<ul><li><b>Answer</b><br>Anchor</li></ul>',
          '<b>Answer</b><br><ol><li>Anchor</li></ol>',
          '<b>Answer<br>Still answer</b>',
          r'\(x\) and \(y\)<br>Anchor',
        ]) {
          expect(splitCardBack(back), isNull, reason: back);
        }
      },
    );
    test('bold or one inline/display expression preserves both HTML parts', () {
      for (final answer in [
        '<b>Answer</b>',
        r'\(x < y\)',
        r'\[x^2\]',
        r'$$x^2$$',
        '<b>{{c1::Answer}}</b>',
      ]) {
        final parts = splitCardBack('$answer<br><i>Hook:</i> Anchor<br>More');
        expect(parts, (answer: answer, anchor: '<i>Hook:</i> Anchor<br>More'));
      }
    });
    testWidgets(
      'display maths and cloze anchor use existing rendering pipeline',
      (tester) async {
        await study(
          tester,
          tags: '',
          maths: true,
          back: r'\[x^2\]<br><i>Hook:</i> {{c1::Anchor}}',
        );
        expect(find.byType(Math), findsWidgets);
        final faces = tester
            .widgetList<CardFace>(find.byType(CardFace))
            .toList();
        expect(
          faces.map((face) => face.html),
          containsAll([r'\[x^2\]', '<i>Hook:</i> {{c1::Anchor}}']),
        );
        expect(
          faces
              .where((face) => face.html.contains('Anchor'))
              .single
              .revealCloze,
          isTrue,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
