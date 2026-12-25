import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/application/stats_service.dart';
import 'package:health_anki_flutter/features/review/data/card_search_index.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/primer_screen.dart';

import '../../test/support/recall_acceptance_fixture.dart';
import 'demo_content.dart';
import 'shooter.dart';

/// How long the app itself works on one frame of the moments he feels, on an
/// invented library of a real one's size. Not part of the test suite: it
/// writes numbers and never fails on a slow machine. Debug code on a laptop,
/// so only the difference between two versions means anything.
///   RECALL_LOOK_OUT=dir ./tool/flutterw test --no-pub tool/look/speed_test.dart
SanitizedRecallDataset bigLibrary(DateTime now) {
  final demo = demoLibrary(now: now, due: 60);
  final big = SanitizedRecallDataset.productionScale(now: now);
  const pages = 349;
  final tags = <String, String>{};
  final cards = [
    for (var i = 0; i < SanitizedRecallDataset.cardCount; i++)
      () {
        final json = demo.cards[i % demo.cards.length].toJson();
        final guid = 'sanitized-guid-${i + 1}';
        tags[guid] = 'weekly node::n${i % pages} priority';
        return ReviewCard.fromJson({
          ...json,
          'id': i + 1,
          'guid': guid,
          'front': '${json['front']} <i>No. $i</i>',
          'tags': tags[guid],
        });
      }(),
  ];
  return SanitizedRecallDataset(
    now: demo.now,
    decks: demo.decks,
    cards: cards,
    reviews: big.reviews,
    noteTags: tags,
    conceptNodes: [
      for (var i = 0; i < pages; i++)
        ConceptNodeInfo(
          nodeId: 'n$i',
          title: '${demo.conceptPages[i % 24].title} $i',
          module: 'Chapter ${i % 22}',
        ),
    ],
    conceptPages: [
      for (var i = 0; i < pages; i++)
        ConceptPage(
          nodeId: 'n$i',
          title: '${demo.conceptPages[i % 24].title} $i',
          // Every one is as long as a real one.
          bodyHtml: demo.conceptPages[0].bodyHtml,
          figureSvg: demo.conceptPages[0].figureSvg,
          extraFigures: demo.conceptPages[i % 24].extraFigures,
          updatedAt: demo.now.subtract(Duration(days: i)),
        ),
    ],
  );
}

void main() {
  setUpAll(loadLookFonts);
  final times = <String, List<double>>{};
  void note(String name, Stopwatch watch) =>
      (times[name] ??= []).add(watch.elapsedMicroseconds / 1000);

  tearDownAll(() {
    final out = Platform.environment['RECALL_LOOK_OUT'] ?? 'build/look';
    File('$out/speed-${DateTime.now().microsecondsSinceEpoch}.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(times));
  });

  testWidgets('moments', (tester) async {
    final look = Look(tester, cover);
    final now = DateTime.now().toUtc();
    await look.open(library: bigLibrary(now));

    /// Works off [act] and one frame.
    Future<void> frame(String name, Future<void> Function() act) async {
      final watch = Stopwatch()..start();
      await act();
      await tester.pump();
      note(name, watch..stop());
    }

    Future<void> press(
      String name,
      Finder target, {
      bool moving = false,
    }) async {
      final at = tester.getCenter(target.first);
      final finger = await tester.startGesture(at);
      await tester.pump(const Duration(milliseconds: 40));
      await frame(name, finger.up);
      if (moving) {
        // The motion that follows, at 120 pictures a second.
        for (var i = 0; i < 40; i++) {
          final watch = Stopwatch()..start();
          await tester.pump(const Duration(microseconds: 8333));
          note(name == 'warm-up' ? name : '$name, in motion', watch..stop());
        }
      }
      await look.settle();
      await tester.pump(const Duration(milliseconds: 600));
    }

    for (var i = 0; i < 18; i++) {
      await press(
        i < 5 ? 'warm-up' : 'show answer',
        find.text('Show answer').hitTestable(),
        moving: true,
      );
      await press(
        i < 5 ? 'warm-up' : 'next card',
        find.text('Good').hitTestable(),
        moving: true,
      );
    }
    for (var i = 0; i < 12; i++) {
      final warm = i < 3;
      await press(warm ? 'warm-up' : 'open Read', find.text('Read'));
      await press(warm ? 'warm-up' : 'open Stats', find.text('Stats'));
      await press(warm ? 'warm-up' : 'back to Study', find.text('Study'));
    }
    await press('warm-up', find.text('Read'));
    for (var i = 0; i < 10; i++) {
      final warm = i < 2;
      await press(
        warm ? 'warm-up' : 'open an explainer',
        find.byType(PrimerTitle).hitTestable(),
      );
      await press('warm-up', find.byKey(const Key('recall_page_back')));
    }
    final chapter = find.byKey(
      const ValueKey('recall_chapter_Chapter 0'),
      skipOffstage: false,
    );
    final list = find
        .descendant(
          of: find.byKey(const PageStorageKey('recall_read')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(chapter, 300, scrollable: list);
    await look.settle();
    for (var i = 0; i < 12; i++) {
      await press(i < 2 ? 'warm-up' : 'open a chapter', chapter);
    }
    await look.toTop();
    final field = find.byKey(const Key('recall_primer_search'));
    for (var round = 0; round < 5; round++) {
      for (final word in ['gradient', 'softmax', 'probabilit']) {
        for (var n = 1; n <= word.length; n++) {
          await frame(
            round == 0 ? 'warm-up' : 'type a letter',
            () => tester.enterText(field, word.substring(0, n)),
          );
          await look.load();
          // The cards come from another isolate the first time.
          if (round == 0) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 60)),
            );
            await look.load();
          }
        }
        await tester.enterText(field, '');
        await look.load();
      }
    }
    expect(find.text('Topics'), findsNothing);
    await look.close();
    // A phone builds no tree for a screen reader unless one is on.
  }, semanticsEnabled: false);

  test('sums', () async {
    final now = DateTime.now().toUtc();
    final library = bigLibrary(now);
    for (var i = 0; i < 24; i++) {
      final watch = Stopwatch()..start();
      StatsService.computeNodeRetention(
        reviewLog: library.reviews,
        noteTags: library.noteTags,
        conceptNodes: library.conceptNodes,
        now: now,
      );
      note(i < 4 ? 'warm-up' : 'weak topics', watch..stop());
    }
    final snapshot = jsonEncode({
      'savedAt': now.toIso8601String(),
      'decks': [for (final deck in library.decks) deck.toJson()],
      'queue': [for (final card in library.cards) card.toJson()],
    });
    late CardSearchIndex index;
    for (var i = 0; i < 24; i++) {
      final watch = Stopwatch()..start();
      index = await CardSearchIndex.build('me', [snapshot]);
      note(i < 4 ? 'warm-up' : 'first letter: list the cards', watch..stop());
    }
    for (var i = 0; i < 60; i++) {
      final watch = Stopwatch()..start();
      index.find('me', const ['gradient', 'zebra', 'probab'][i % 3]);
      note(i < 6 ? 'warm-up' : 'look through the cards', watch..stop());
    }
  });
}
