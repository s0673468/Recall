import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

Future<Uint8List?> downloadCardImage(
  Uri uri,
  int maxImageBytes,
  Duration timeout,
) async {
  final abort = web.AbortController();
  try {
    return await (() async {
      // A browser HTTP cache is shared by all accounts at this origin.
      // Bypass it on both reads and writes, even for cacheable image URLs.
      final response = await web.window
          .fetch(
            uri.toString().toJS,
            web.RequestInit(cache: 'no-store', signal: abort.signal),
          )
          .toDart;
      final contentLength = int.tryParse(
        response.headers.get('content-length') ?? '',
      );
      final body = response.body;
      if (response.status != 200 ||
          body == null ||
          (contentLength ?? 0) > maxImageBytes) {
        return null;
      }
      final reader = web.ReadableStreamDefaultReader(body);
      final buffer = BytesBuilder(copy: false);
      while (true) {
        final chunk = await reader.read().toDart;
        if (chunk.done) return buffer.takeBytes();
        final bytes = (chunk.value as JSUint8Array).toDart;
        if (buffer.length + bytes.length > maxImageBytes) return null;
        buffer.add(bytes);
      }
    })().timeout(timeout);
  } finally {
    abort.abort();
  }
}
