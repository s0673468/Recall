import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;

import 'card_image_disk.dart';

const _cacheChannel = MethodChannel('com.german.ankiReview/cardImageCache');

CardImageDisk createCardImageDisk() {
  Directory? resolved;
  return FileCardImageDisk(
    directory: () async => resolved ??= await _resolveCacheRoot(),
  );
}

Future<Directory> _resolveCacheRoot() async {
  String? path;
  try {
    // Recall's Android engine leaves the path_provider JNI plugins
    // unregistered, so Android answers through Recall's own channel.
    path = await _cacheChannel.invokeMethod<String>('cacheDirectory');
  } on MissingPluginException {
    // Engines without that channel use the app's private temporary directory.
    path = Directory.systemTemp.path;
  }
  if (path == null || path.isEmpty) {
    throw const FileSystemException('App cache directory unavailable');
  }
  return Directory('$path/recall-card-images-v1');
}

class FileCardImageDisk implements CardImageDisk {
  FileCardImageDisk({
    required this.directory,
    this.maxBytes = 200 * 1024 * 1024,
  });

  final Future<Directory> Function() directory;
  final int maxBytes;

  @override
  Future<Uint8List?> read(String owner, String key) async {
    final file = File('${(await directory()).path}/$owner/$key');
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    await file.setLastModified(DateTime.now());
    return bytes;
  }

  @override
  Future<void> write(String owner, String key, Uint8List bytes) async {
    if (bytes.length > maxBytes) return;
    final root = await directory();
    final folder = await Directory(
      '${root.path}/$owner',
    ).create(recursive: true);
    final file = File('${folder.path}/$key');
    if (await file.exists()) return;

    // Count all owner folders, including ones left behind by an interrupted
    // sign-out. Evict before writing so the on-disk cap also holds mid-write.
    final entries = <({File file, FileStat stat})>[];
    var used = 0;
    await for (final entry in root.list(recursive: true, followLinks: false)) {
      if (entry is! File) continue;
      final stat = await entry.stat();
      entries.add((file: entry, stat: stat));
      used += stat.size;
    }
    if (used + bytes.length > maxBytes) {
      entries.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
      for (final entry in entries) {
        await entry.file.delete();
        used -= entry.stat.size;
        if (used + bytes.length <= maxBytes) break;
      }
    }

    final temporary = File('${file.path}.part');
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(file.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  @override
  Future<void> clear(String owner) async {
    final folder = Directory('${(await directory()).path}/$owner');
    if (await folder.exists()) await folder.delete(recursive: true);
  }
}
