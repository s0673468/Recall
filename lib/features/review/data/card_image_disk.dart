import 'dart:typed_data';

abstract interface class CardImageDisk {
  Future<Uint8List?> read(String owner, String key);
  Future<void> write(String owner, String key, Uint8List bytes);
  Future<void> clear(String owner);
}
