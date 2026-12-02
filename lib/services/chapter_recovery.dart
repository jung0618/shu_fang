import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'chapter_save_queue.dart';
import 'storage_paths.dart';

class ChapterPreviousVersion {
  final ChapterAddress address;
  final String text;
  final DateTime capturedAt;
  const ChapterPreviousVersion(this.address, this.text, this.capturedAt);
}

class ChapterRecovery {
  static Future<ChapterPreviousVersion?> readPrevious(
    ChapterAddress address,
  ) async {
    final file = await _chapterFile(address, previous: true);
    if (file == null) return null;
    final capturedAt = await file.lastModified();
    final bytes = await _readBytes(file);
    if (await file.lastModified() != capturedAt) {
      throw const FormatException('读取期间上一版已变化。');
    }
    return ChapterPreviousVersion(address, utf8.decode(bytes), capturedAt);
  }

  static Future<String?> readDiskSha256(ChapterAddress address) async {
    final file = await _chapterFile(address);
    if (file == null) return null;
    return sha256.convert(await _readBytes(file)).toString();
  }

  static Future<File?> _chapterFile(
    ChapterAddress address, {
    bool previous = false,
  }) async {
    if (!StoragePaths.validName(address.book) ||
        !StoragePaths.validName(address.chapter)) {
      return null;
    }
    if (await FileSystemEntity.type(address.root, followLinks: false) !=
        FileSystemEntityType.directory) {
      return null;
    }
    var path = await Directory(address.root).resolveSymbolicLinks();
    final sep = Platform.pathSeparator;
    for (final part in [
      'books',
      address.book,
      'chapters',
      if (previous) '.recovery',
    ]) {
      path = '$path$sep$part';
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.directory ||
          await Directory(path).resolveSymbolicLinks() != path) {
        return null;
      }
    }
    final suffix = previous ? '.md.previous' : '.md';
    final file = File('$path$sep${address.chapter}$suffix');
    return await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file
        ? file
        : null;
  }

  static Future<List<int>> _readBytes(File file) async {
    const maxBytes = 4 * 1024 * 1024;
    final bytes = await file
        .openRead(0, maxBytes + 1)
        .fold<List<int>>(<int>[], (all, part) => all..addAll(part));
    if (bytes.length > maxBytes) throw const FormatException('版本文件过大。');
    return bytes;
  }
}
