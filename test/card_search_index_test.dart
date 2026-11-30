import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/data/card_search_index.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

ReviewCard _card(int id, String front, String back) => ReviewCard.fromJson({
  'id': id,
  'guid': 'sample-$id',
  'deck_id': 5,
  'front': front,
  'back': back,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'every hit belongs to the active snapshot and contains the query',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalReviewStore(androidLocks: false);
      const decks = [DeckRow(deckId: 5, name: 'Sample::Vocabulary')];
      final random = Random(77);
      const owners = ['sample-a', 'sample-b'];
      final cards = {
        for (final owner in owners)
          owner: List.generate(96, (i) {
            final word = 'Pão ${random.nextInt(12)}';
            return _card(
              i,
              i.isEven ? '<b>$word</b>' : 'Sample $i',
              i.isOdd ? '{{c1::$word}}' : 'Sample $i',
            );
          }),
      };

      for (final owner in owners) {
        final mine = cards[owner]!;
        await store.activateOwner(owner);
        await store.saveSnapshot(decks: decks, queue: mine.take(48).toList());
        await store.saveSnapshot(
          decks: decks,
          deckId: 5,
          queue: mine.skip(48).toList(),
        );
      }

      for (final owner in owners) {
        await store.activateOwner(owner);
        final mine = cards[owner]!;
        final other = owners.singleWhere((candidate) => candidate != owner);
        expect(await store.searchSnapshots(other), isEmpty);
        final index = await CardSearchIndex.build(
          owner,
          await store.searchSnapshots(owner),
        );
        for (var i = 0; i < 12; i++) {
          final query = 'PA\u0303O $i';
          final folded = foldCardSearchText(query);
          final expected = mine
              .where(
                (card) =>
                    foldCardSearchText(card.front).contains(folded) ||
                    foldCardSearchText(card.back).contains(folded),
              )
              .map((card) => card.id)
              .toSet();
          final hits = index.find(owner, query);
          expect(index.find(other, query), isEmpty);
          expect(hits.map((hit) => hit.card.id).toSet(), expected);
          for (final hit in hits) {
            expect(hit.card.front, mine[hit.card.id].front);
            expect(hit.card.back, mine[hit.card.id].back);
            expect(foldCardSearchText(hit.match), contains(folded));
            expect(hit.deck, 'Sample › Vocabulary');
          }
        }
      }
    },
  );

  test('a latest duplicate replaces its older cached text', () async {
    final index = await CardSearchIndex.build('sample', [
      jsonEncode({
        'savedAt': '2026-11-29T09:00:00Z',
        'queue': [_card(1, 'Old phrase', '').toJson()],
      }),
      '{invalid',
      jsonEncode({
        'savedAt': '2026-11-29T10:00:00Z',
        'queue': [_card(1, 'New phrase', '').toJson()],
      }),
    ]);
    expect(index.find('sample', 'old phrase'), isEmpty);
    expect(index.find('sample', 'new phrase').single.card.id, 1);
  });

  test(
    '20,000 cached cards can be queried without reprocessing their text',
    () async {
      final snapshot = jsonEncode({
        'queue': List.generate(
          20000,
          (i) => _card(
            i,
            '<div>Sample $i<br>Vocabulary: café, versão, São Paulo</div>',
            '<b>Answer number $i</b> with a short explanation.',
          ).toJson(),
        ),
      });
      final watch = Stopwatch()..start();
      final index = await CardSearchIndex.build('sample', [snapshot]);
      final buildMs = watch.elapsedMilliseconds;
      expect(index.find('sample', 'answer number 19999').single.card.id, 19999);
      watch.reset();
      const passes = 30;
      for (var i = 0; i < passes; i++) {
        expect(index.find('sample', 'missing phrase $i'), isEmpty);
      }
      final averageMs = watch.elapsedMicroseconds / (passes * 1000);
      // Measured, with no machine-dependent test threshold.
      // ignore: avoid_print
      print(
        '20,000 cards: indexed in ${buildMs}ms, full scan ${averageMs.toStringAsFixed(2)}ms',
      );
    },
  );
}
