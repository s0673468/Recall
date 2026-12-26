import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;
import 'package:health_anki_flutter/features/review/data/card_search_index.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

ReviewCard _card(int id, String front, String back, {int deckId = 5}) =>
    ReviewCard.fromJson({
      'id': id,
      'guid': 'sample-$id',
      'deck_id': deckId,
      'front': front,
      'back': back,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('search agrees with the full Unicode decomposition', () {
    final random = Random(776);
    const parts = [
      'abc',
      'ƂÇ',
      'É',
      'Æ',
      'Ø',
      'Ü',
      'ĩ',
      'ã',
      '안녕',
      '🚲',
      'अ',
      'å',
      'a\u0301',
      'ß',
      '\u0301',
      'İ',
      'K',
      '𝔻',
      '0',
      '\n',
      ' ',
      '   ',
      '\t',
      '\u2028',
      '\u00a0',
      '\ufeff',
      '\u2002',
      '\u3000',
      '名',
      'ς',
      '   \r\n',
    ];
    final marks = RegExp(r'\p{M}', unicode: true);
    final spaces = RegExp(r'\s+');
    for (var i = 0; i < 1000; i++) {
      final text = List.generate(
        i % 18,
        (_) => parts[random.nextInt(parts.length)],
      ).join();
      final expected = unicode
          .nfd(text.toLowerCase())
          .replaceAll(marks, '')
          .replaceAll(spaces, ' ')
          .trim();
      expect(foldCardSearchText(text), expected, reason: text);
    }
  });

  test('plain and marked up faces keep the same spacing and visible words', () {
    expect(cardSearchText('  yes &amp; \n no  '), 'yes & no');
    expect(cardSearchText('\t{{c1::Pão::hidden}}\n\n é bom  '), 'Pão é bom');
    expect(cardSearchText('A&lt;b&gt;  B'), 'A<b> B');
    expect(cardSearchText('x<br> <i>y</i>\t z'), 'x y z');
  });

  test(
    'every hit belongs to the active snapshot and contains the query',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalReviewStore(androidLocks: false);
      const decks = [
        DeckRow(deckId: 5, name: 'Sample::Vocabulary'),
        DeckRow(deckId: 6, name: 'Sample::Other'),
      ];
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
              deckId: i < 48 ? 6 : 5,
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
            expect(
              hit.deck,
              hit.card.id < 48 ? 'Sample › Other' : 'Sample › Vocabulary',
            );
          }
        }
      }
    },
  );

  test(
    'a sync removing a deck hides cards from older per-deck snapshots',
    () async {
      const owner = 'sample-owner';
      const retained = DeckRow(deckId: 5, name: 'Sample::Renamed');
      const removed = DeckRow(deckId: 9, name: 'Sample::Removed');
      final old = jsonEncode({
        'savedAt': '2026-11-29T09:00:00Z',
        'decks': [
          const DeckRow(deckId: 5, name: 'Old name').toJson(),
          removed.toJson(),
        ],
        'queue': [
          _card(1, 'Sample phrase', '').toJson(),
          _card(2, 'Sample phrase', '', deckId: 9).toJson(),
        ],
      });
      final initial = await CardSearchIndex.build(owner, [old]);
      expect(initial.find(owner, 'sample phrase').map((hit) => hit.card.id), [
        1,
        2,
      ]);

      final afterSync = jsonEncode({
        'savedAt': '2026-11-29T10:00:00Z',
        'decks': [retained.toJson()],
        'queue': [],
      });
      final synced = await CardSearchIndex.build(owner, [old, afterSync]);
      final hit = synced.find(owner, 'sample phrase').single;
      expect(hit.card.id, 1);
      expect(hit.deck, 'Sample › Renamed');

      final emptyCatalog = jsonEncode({
        'savedAt': '2026-11-29T11:00:00Z',
        'decks': [],
        'queue': [],
      });
      final empty = await CardSearchIndex.build(owner, [
        old,
        afterSync,
        emptyCatalog,
      ]);
      expect(empty.find(owner, 'sample phrase'), isEmpty);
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

  test('words may stand apart when nothing says the phrase itself', () async {
    final index = await CardSearchIndex.build('sample', [
      jsonEncode({
        'queue': [
          _card(1, 'Softmax', 'It gives probabilities.').toJson(),
          _card(2, 'Probabilities from a softmax', '').toJson(),
          _card(3, 'Plain', 'The softmax probabilities.').toJson(),
          _card(4, 'Softmax probabilities', '').toJson(),
          _card(5, 'Softmax alone', 'Nothing else.').toJson(),
        ],
      }),
    ]);
    List<int> ids(String query) => [
      for (final hit in index.find('sample', query)) hit.card.id,
    ];
    expect(ids('softmax'), [1, 2, 4, 5, 3]);
    expect(ids('softmax probabilities'), [4, 3]);
    // Any order, and a half-typed word. Both in the question come first.
    expect(ids('prob softmax'), [2, 4, 1, 3]);
    expect(ids('softmax zebra'), isEmpty);
    expect(
      index.find('sample', 'prob softmax')[2].match,
      'It gives probabilities.',
    );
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
