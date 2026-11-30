import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/data/card_image_cache.dart';
import 'package:health_anki_flutter/features/review/data/card_image_disk_io.dart';

void main() {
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

  test('only the same owner can reopen a cached file offline', () async {
    final online = CardImageCache(disk: disk, fetch: (_) async => sample)
      ..activate(ownerA);
    expect(await online.load(ownerA, image), sample);

    int requests = 0;
    final offline = CardImageCache(
      disk: disk,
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
    expect(await Directory('${directory.path}/$ownerA').exists(), isFalse);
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
}
