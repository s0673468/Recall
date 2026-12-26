import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:health_anki_flutter/core/widgets/book/page_turn.dart';
import 'package:health_anki_flutter/core/widgets/book/tailpiece.dart';

void main() {
  Widget page(
    String text,
    Turning turning, {
    bool facing = false,
    bool still = false,
    VoidCallback? onTap,
    ({Object key, Widget child})? next,
  }) => MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: PageTurn(
        pageKey: text,
        next: next,
        turning: turning,
        facing: facing,
        child: Center(
          child: TextButton(onPressed: onTap ?? () {}, child: Text(text)),
        ),
      ),
    ),
  );
  testWidgets('a waiting page cannot take focus or survive a change of plan', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      page(
        'current',
        Turning.on,
        next: (
          key: 'later',
          child: Focus(focusNode: node, child: const Text('later')),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('later', skipOffstage: false), findsOneWidget);
    expect(node.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('later'), findsNothing);
    await tester.pumpWidget(
      page(
        'changed',
        Turning.still,
        next: (key: 'more', child: const Text('more')),
      ),
    );
    expect(find.text('changed'), findsOneWidget);
    expect(find.text('later', skipOffstage: false), findsNothing);
    // Switching away also cancels work that hasn't started.
    await tester.pumpWidget(page('elsewhere', Turning.still));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('more', skipOffstage: false), findsNothing);
    expect(find.text('elsewhere'), findsOneWidget);
  });
  final paper = find.descendant(
    of: find.byType(PageTurn),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter.runtimeType.toString() == '_TurnPainter',
    ),
  );

  for (final turning in Turning.values) {
    for (final facing in [false, true]) {
      testWidgets('${turning.name}, facing $facing: the new page is live at '
          'once and the paper goes', (tester) async {
        var taps = 0;
        await tester.pumpWidget(page('one', Turning.on, facing: facing));
        await tester.pumpWidget(
          page('two', turning, facing: facing, onTap: () => taps++),
        );
        expect(find.text('one'), findsNothing);
        expect(paper, turning == Turning.still ? findsNothing : findsOneWidget);
        await tester.tap(find.text('two'));
        expect(taps, 1);
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull);
        }
        expect(paper, findsNothing);
      });
    }
  }

  testWidgets('a page turned in the middle of a turn leaves nothing behind', (
    tester,
  ) async {
    await tester.pumpWidget(page('one', Turning.on));
    await tester.pumpWidget(page('two', Turning.on));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpWidget(page('three', Turning.again));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpWidget(page('two', Turning.undo));
    expect(find.text('two'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(paper, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without motion the page simply changes', (tester) async {
    await tester.pumpWidget(page('one', Turning.on, still: true));
    await tester.pumpWidget(page('two', Turning.on, still: true));
    expect(paper, findsNothing);
    expect(find.text('two'), findsOneWidget);
  });

  test('a day has one drawing, inside its circle, that comes to rest', () {
    for (var day = 0; day < 400; day++) {
      final date = DateTime.utc(2026, 1, 1, 3).add(Duration(days: day));
      final a = Pendulums.of(date), b = Pendulums.of(date);
      for (var i = 0; i <= Pendulums.rounds; i++) {
        final at = a.at(i + .3);
        expect(at, b.at(i + .3));
        expect(at.distance, lessThanOrEqualTo(1));
      }
      expect(a.at(Pendulums.rounds.toDouble()).distance, lessThan(.25));
    }
  });
}
