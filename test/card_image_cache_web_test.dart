@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/data/card_image_cache.dart';
import 'package:web/web.dart' as web;

void main() {
  test('a cacheable image URL fetches the new owner bytes on web', () async {
    const url = 'https://sample.invalid/card.png';
    final fetchName = 'fetch'.toJS;
    final original = globalContext.getProperty<JSFunction>(fetchName);
    addTearDown(() => globalContext.setProperty(fetchName, original));
    final modes = <String>[];
    const ownerA = [1, 2, 3];
    const ownerB = [4, 5, 6];
    var serverBytes = ownerA;
    List<int>? browserCache;

    globalContext.setProperty(
      fetchName,
      ((JSString requestedUrl, JSObject init) {
        expect(requestedUrl.toDart, url);
        final mode = init.getProperty<JSString>('cache'.toJS).toDart;
        modes.add(mode);
        final bytes = mode == 'no-store'
            ? serverBytes
            : (browserCache ??= serverBytes);
        return Future.value(web.Response(Uint8List.fromList(bytes).toJS)).toJS;
      }).toJS,
    );

    final cache = CardImageCache()..activate('sample-a');
    expect(await cache.load('sample-a', url), ownerA);
    serverBytes = ownerB;
    cache.activate('sample-b');
    expect(await cache.load('sample-a', url), isNull);
    expect(await cache.load('sample-b', url), ownerB);
    expect(modes, ['no-store', 'no-store']);
  });
}
