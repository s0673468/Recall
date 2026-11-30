import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/data/card_image_cache.dart';
import 'package:health_anki_flutter/features/review/data/card_image_disk_io.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_face.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/card_image_scope.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const image = 'https://sample.invalid/figures/one.png';
  const ownerA = 'aaaaaaaaaaaaaaaaaaaaaaaa';
  const ownerB = 'bbbbbbbbbbbbbbbbbbbbbbbb';
  final sample = Uint8List.fromList([1, 2, 3, 4]);
  final other = Uint8List.fromList([5, 6, 7, 8]);
  late Directory directory;
  late FileCardImageDisk disk;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('recall-image-fixture-');
    disk = FileCardImageDisk(directory: () async => directory);
  });
  tearDown(() => directory.delete(recursive: true));

  testWidgets('card widget diagnostics hide the signed media URL', (
    tester,
  ) async {
    const token = 'invented-query-token';
    const signedImage = '$image?token=$token';
    final cache = CardImageCache(disk: disk, fetch: (_) async => null)
      ..activate(ownerA);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: CardImageScope(
            cache: cache,
            owner: ownerA,
            child: const CardFace(
              html: '<img src="$signedImage" alt="Sample media">',
              hasLatex: false,
              style: TextStyle(fontSize: 20),
            ),
          ),
        ),
      );
      final tree = tester.binding.rootElement!.toStringDeep();
      expect(tree, contains(CardImageCache.imageKey(ownerA, signedImage)));
      expect(tree, isNot(contains(signedImage)));
      expect(tree, isNot(contains(token)));
      expect(tree, isNot(contains(image)));
      await tester.pumpWidget(const SizedBox.shrink());
      await cache.release();
    });
  });

  test('only the same owner can reopen a cached file offline', () async {
    const channel = MethodChannel('com.german.ankiReview/cardImageCache');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'cacheDirectory');
      return directory.path;
    });
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final online = CardImageCache(fetch: (_) async => sample)..activate(ownerA);
    expect(await online.load(ownerA, image), sample);
    final ownerDirectory = Directory(
      '${directory.path}/recall-card-images-v1/$ownerA',
    );
    expect(await ownerDirectory.exists(), isTrue);

    int requests = 0;
    final offline = CardImageCache(
      fetch: (_) async {
        requests++;
        throw StateError('Synthetic offline');
      },
    )..activate(ownerB);
    expect(await offline.load(ownerA, image), isNull);
    expect(await offline.load(ownerB, image), isNull);
    expect(requests, 1);
    offline.activate(ownerA);
    expect(await offline.load(ownerA, image), sample);
    expect(requests, 1);

    await offline.release();
    expect(await ownerDirectory.exists(), isFalse);
    offline.activate(ownerA);
    expect(await offline.load(ownerA, image), isNull);
  });

  test('an in-flight download cannot repopulate a released account', () async {
    final fetching = Completer<void>();
    final finished = Completer<Uint8List>();
    final cache = CardImageCache(
      disk: disk,
      fetch: (_) {
        if (fetching.isCompleted) return Future.value(other);
        fetching.complete();
        return finished.future;
      },
    )..activate(ownerA);
    final old = cache.load(ownerA, image);
    await fetching.future;
    await cache.release();
    cache.activate(ownerB);
    expect(await cache.load(ownerB, image), other);
    finished.complete(sample);
    expect(await old, isNull);
    expect(await Directory('${directory.path}/$ownerA').exists(), isFalse);
    expect(await cache.load(ownerB, image), other);
    expect(await cache.load(ownerA, image), isNull);
  });

  test(
    'the disk limit evicts the least recently used image across owners',
    () async {
      final bounded = FileCardImageDisk(
        directory: () async => directory,
        maxBytes: 8,
      );
      await bounded.write(ownerA, 'first', sample);
      await bounded.write(ownerA, 'second', sample);
      final first = File('${directory.path}/$ownerA/first');
      final second = File('${directory.path}/$ownerA/second');
      await first.setLastModified(DateTime(2024, 1, 1));
      await second.setLastModified(DateTime(2024, 1, 2));
      expect(await bounded.read(ownerA, 'first'), sample);
      await bounded.write(ownerB, 'third', other);
      expect(await bounded.read(ownerA, 'second'), isNull);
      expect(await bounded.read(ownerA, 'first'), sample);
      expect(await bounded.read(ownerA, 'third'), isNull);
      expect(await bounded.read(ownerB, 'third'), other);
    },
  );

  test('without the Android channel the disk falls back to app temp', () async {
    // The channel has no handler here, as on an engine without MainActivity.
    const owner = 'cccccccccccccccccccccccc';
    final fallback = createCardImageDisk();
    final folder = Directory(
      '${Directory.systemTemp.path}/recall-card-images-v1/$owner',
    );
    addTearDown(() async {
      if (await folder.exists()) await folder.delete(recursive: true);
    });

    await fallback.write(owner, 'one', sample);
    expect(await folder.exists(), isTrue);
    expect(await fallback.read(owner, 'one'), sample);
    await fallback.clear(owner);
    expect(await folder.exists(), isFalse);
  });
}
