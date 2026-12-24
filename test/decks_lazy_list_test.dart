import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/data/recall_api.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/decks_screen.dart';
import 'package:house_style/house_style.dart';

class _DeckController extends ChangeNotifier implements ReviewController {
  _DeckController(List<DeckRow> decks)
    : state = ReviewState(loading: false, decks: decks);

  @override
  final ReviewState state;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CountsApi implements RecallApi {
  _CountsApi(this.decks);

  final List<DeckRow> decks;
  int calls = 0;
  bool fail = false;
  Set<int> empty = const {};

  @override
  Future<Map<int, ({int due, int neu})>> fetchDeckCounts() async {
    calls++;
    if (fail) throw StateError('Invented count failure');
    return {
      for (var index = 0; index < decks.length; index++)
        decks[index].deckId: empty.contains(decks[index].deckId)
            ? (due: 0, neu: 0)
            : (due: index + 1, neu: 2),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_CountsApi> _pumpDecks(
  WidgetTester tester,
  List<DeckRow> decks, {
  _CountsApi? api,
  ValueChanged<int?>? onStudyDeck,
  double width = 390,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final controller = _DeckController(decks);
  addTearDown(controller.dispose);
  final counts = api ?? _CountsApi(decks);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildHouseTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: DecksScreen(
          controller: controller,
          api: counts,
          onStudyDeck: onStudyDeck ?? (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return counts;
}

void main() {
  testWidgets(
    'one request serves the whole list, and a failed one leaves decks open',
    (tester) async {
      final semantics = tester.ensureSemantics();
      const decks = [
        DeckRow(deckId: 11, name: 'Invented core::First deck'),
        DeckRow(deckId: 12, name: 'Invented core::Second deck'),
      ];
      final quiet = find.bySemanticsLabel(RegExp('nothing waiting'));
      final opened = <int?>[];
      final api = _CountsApi(decks)..fail = true;
      await _pumpDecks(tester, decks, api: api, onStudyDeck: opened.add);
      expect(api.calls, 1);
      // Unknown is not empty, and not a fault he has to deal with either.
      expect(quiet, findsNothing);
      expect(find.textContaining(RegExp('load|Retry|0')), findsNothing);
      await tester.tap(find.byKey(const Key('recall_deck_row_12')));
      expect(opened, [12]);

      api
        ..fail = false
        ..empty = {12};
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpDecks(tester, decks, api: api);
      expect(api.calls, 2);
      expect(quiet, findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );
}
