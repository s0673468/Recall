import 'dart:typed_data';

import 'package:http/http.dart' as http;

Future<Uint8List?> downloadCardImage(
  Uri uri,
  int maxImageBytes,
  Duration timeout,
) async {
  final client = http.Client();
  try {
    return await (() async {
      final response = await client.send(http.Request('GET', uri));
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > maxImageBytes) {
        return null;
      }
      final buffer = BytesBuilder(copy: false);
      await for (final bytes in response.stream) {
        if (buffer.length + bytes.length > maxImageBytes) return null;
        buffer.add(bytes);
      }
      return buffer.takeBytes();
    })().timeout(timeout);
  } finally {
    client.close();
  }
}
