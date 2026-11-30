import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'card_image_disk.dart';
import 'card_image_download_io.dart'
    if (dart.library.js_interop) 'card_image_download_web.dart';
import 'card_image_disk_stub.dart'
    if (dart.library.io) 'card_image_disk_io.dart';

class CardImageCache {
  CardImageCache({CardImageDisk? disk, Future<Uint8List?> Function(Uri)? fetch})
    : _disk = disk ?? createCardImageDisk(),
      _fetch =
          fetch ??
          ((uri) => downloadCardImage(uri, _maxImageBytes, _downloadTimeout));

  static const _maxImageBytes = 12 * 1024 * 1024;
  static const _downloadTimeout = Duration(seconds: 15);
  final CardImageDisk? _disk;
  final Future<Uint8List?> Function(Uri) _fetch;
  Future<void> _diskTail = Future<void>.value();
  final _inFlight = <Uri, Future<Uint8List?>>{};
  String? _owner;
  int _generation = 0;

  void activate(String owner) {
    if (owner == _owner) return;
    unawaited(release());
    _owner = owner;
  }

  Future<void> release() {
    final owner = _owner;
    _owner = null;
    _generation++;
    _inFlight.clear();
    if (owner == null) return Future<void>.value();
    return _diskOperation<void>(() async => _disk?.clear(owner));
  }

  static String imageKey(String owner, String url) =>
      sha256.convert(utf8.encode('$owner\n$url')).toString();

  Future<Uint8List?> load(String owner, String url) async {
    if (owner != _owner) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || !uri.hasAuthority) return null;
    final pending = _inFlight[uri];
    if (pending != null) return pending;
    final generation = _generation;
    final request = _load(owner, uri, () => generation == _generation);
    _inFlight[uri] = request;
    try {
      return await request;
    } finally {
      if (identical(_inFlight[uri], request)) _inFlight.remove(uri);
    }
  }

  Future<Uint8List?> _load(
    String owner,
    Uri uri,
    bool Function() isCurrent,
  ) async {
    final key = imageKey(owner, uri.toString());
    final cached = await _diskOperation(() async => _disk?.read(owner, key));
    if (!isCurrent()) return null;
    if (cached != null) return cached;
    try {
      final bytes = await _fetch(uri);
      if (bytes == null || bytes.isEmpty || !isCurrent()) return null;
      await _diskOperation<void>(() async {
        if (isCurrent()) await _disk?.write(owner, key, bytes);
      });
      return isCurrent() ? bytes : null;
    } catch (_) {
      // Missing media, an offline device, or a failed download leaves the
      // existing placeholder. Card text never waits for an image.
      return null;
    }
  }

  Future<T?> _diskOperation<T>(Future<T> Function() action) {
    final run = _diskTail.then((_) async {
      try {
        return await action();
      } catch (_) {
        // Temporary storage is disposable and may be purged by the OS.
        return null;
      }
    });
    _diskTail = run.then((_) {});
    return run;
  }
}
