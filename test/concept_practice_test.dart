import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/concept_practice.dart';
import 'package:house_style/house_style.dart';

NodeRetention _topic(String id, {int misses = 1}) => NodeRetention(
  nodeId: id,
  title: 'Topic $id',
  module: 'Examples',
  reviews: 4,
  againCount: misses,
);

ConceptPage _primer(String id, {String text = '<p>Sample example.</p>'}) =>
    ConceptPage(
      nodeId: id,
      title: 'Reading $id',
      bodyHtml: text,
      updatedAt: DateTime.utc(2025),
    );

Widget _practice(List<NodeRetention> topics, List<ConceptPage> primers) =>
    MaterialApp(
      theme: buildHouseTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ConceptPractice(
            ranked: topics,
            nodes: const [],
            pages: primers,
          ),
        ),
      ),
    );

void main() {
  testWidgets('requires a recent miss and a usable explanation', (
    tester,
  ) async {
    await tester.pumpWidget(
      _practice(
        [_topic('a', misses: 0), _topic('b'), _topic('c')],
        [_primer('a'), _primer('c', text: '  ')],
      ),
    );
    expect(find.text('2-minute practice'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets(
    'cycles only the first three eligible topics and returns to the same one',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final topics = ['missing', 'a', 'b', 'c', 'd'].map(_topic).toList();
      final primers = ['b', 'a', 'c', 'd'].map(_primer).toList();
      await tester.pumpWidget(_practice(topics, primers));
      Future<void> use(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      expect(find.text('1 of 3'), findsOneWidget);
      for (final id in ['b', 'c', 'a', 'b']) {
        await use('Next topic');
        expect(find.text('Topic $id'), findsOneWidget);
      }
      await use('Check primer');
      expect(
        tester.widget<PrimerScreen>(find.byType(PrimerScreen)).page.nodeId,
        'b',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Topic b'), findsOneWidget);
      await tester.pumpWidget(_practice(topics, [_primer('d')]));
      expect(find.text('Topic d'), findsOneWidget);
      expect(find.text('Next topic'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
