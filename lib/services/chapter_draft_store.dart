import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'storage_paths.dart';
import 'safe_file_writer.dart';

/// Captured synchronously from the save queue. Revision is session-local only.
class ChapterDraftCapture {
  final String root, book, chapter, body;
  final String? baselineSha256;
  final int revision;
  const ChapterDraftCapture({
    required this.root,
    required this.book,
    required this.chapter,
    required this.body,
    required this.baselineSha256,
    required this.revision,
  });
}

class RetainedChapterDraft {
  final String id, body, bodySha256;
  final String? baselineSha256;
  final DateTime capturedAt;
  final int? automaticSlot;
  const RetainedChapterDraft({
    required this.id,
    required this.body,
    required this.bodySha256,
    required this.baselineSha256,
    required this.capturedAt,
    this.automaticSlot,
  });
}

class ChapterDraftPage {
  final List<RetainedChapterDraft> drafts;
  final bool limited;
  final int invalid;
  const ChapterDraftPage(this.drafts, {this.limited = false, this.invalid = 0});
}

/// Explicit, immutable local copies; never a chapter-save or rebase authority.
/// Partial or damaged files stay on disk and cannot be presented as recovered.
class ChapterDraftStore {
  static const maxUnits = 512000;
  static const _maxBytes = 4 * 1024 * 1024;
  static final _hash = RegExp(r'^[a-f0-9]{64}$');
  static final _id = RegExp(r'^\d{16}-[a-f0-9]{32}$');
  static final _random = Random.secure();
  static const automaticLimit = 5;
  static Future<void> _automaticPending = Future<void>.value();

  static void _address(String book, String chapter) {
    if (!StoragePaths.validName(book) || !StoragePaths.validName(chapter)) {
      throw const FormatException('草稿章节身份无效');
    }
  }

  static bool _validText(String text) {
    if (text.length > maxUnits) return false;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit >= 0xd800 && unit <= 0xdbff) {
        if (++i >= text.length) return false;
        final next = text.codeUnitAt(i);
        if (next < 0xdc00 || next > 0xdfff) return false;
      } else if (unit >= 0xdc00 && unit <= 0xdfff) {
        return false;
      }
    }
    return true;
  }

  static Future<Directory?> _directory(
    String root,
    String book,
    String chapter, {
    bool create = false,
    bool automatic = false,
  }) async {
    _address(book, chapter);
    if (await FileSystemEntity.type(root, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('工作区不是普通目录');
    }
    var path = await Directory(root).resolveSymbolicLinks();
    final bucket =
        sha256.convert(utf8.encode('$book\u0000$chapter')).toString();
    for (final part in [
      '.shufang',
      'drafts',
      bucket,
      if (automatic) 'automatic',
    ]) {
      path = '$path${Platform.pathSeparator}$part';
      var type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound && create) {
        await Directory(path).create();
        type = await FileSystemEntity.type(path, followLinks: false);
      }
      if (type == FileSystemEntityType.notFound) return null;
      if (type != FileSystemEntityType.directory ||
          await Directory(path).resolveSymbolicLinks() != path) {
        throw const FileSystemException('草稿目录不是独立普通目录');
      }
    }
    return Directory(path);
  }

  static Future<RetainedChapterDraft> retain(ChapterDraftCapture capture) =>
      _retain(capture);

  /// Fixed automatic slots rotate only verified application-owned copies.
  /// Manual copies and damaged/unfinished evidence are never rotated.
  static Future<RetainedChapterDraft> retainAutomatic(
    ChapterDraftCapture capture,
  ) {
    // Reserve order synchronously, before any filesystem await. A single local
    // writer also covers alternate path spellings for the same workspace.
    final operation = _automaticPending.then(
      (_) => _retain(capture, automatic: true),
    );
    // Only the scheduling tail absorbs failure; the caller receives it.
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _automaticPending = settled;
    return operation;
  }

  static Future<RetainedChapterDraft> _retain(
    ChapterDraftCapture capture, {
    bool automatic = false,
  }) async {
    if (!_validText(capture.body) ||
        (capture.baselineSha256 != null &&
            !_hash.hasMatch(capture.baselineSha256!))) {
      throw const FormatException('正文过长、字符不完整或版本身份无效');
    }
    final dir =
        (await _directory(
          capture.root,
          capture.book,
          capture.chapter,
          create: true,
          automatic: automatic,
        ))!;
    final root = await Directory(capture.root).resolveSymbolicLinks();
    int? slot;
    if (automatic) {
      // Stop after a partial/foreign write rather than accumulating new files.
      final allowed = {for (var i = 0; i < automaticLimit; i++) '$i.json'};
      await for (final entity in dir.list(followLinks: false)) {
        if (!allowed.contains(entity.path.split(Platform.pathSeparator).last)) {
          throw const FileSystemException('自动副本目录含未决文件，请先手动保留草稿');
        }
      }
      RetainedChapterDraft? oldest, latest;
      for (var i = 0; i < automaticLimit; i++) {
        final type = await FileSystemEntity.type(
          '${dir.path}${Platform.pathSeparator}$i.json',
          followLinks: false,
        );
        if (type == FileSystemEntityType.notFound) {
          slot ??= i;
          continue;
        }
        final copy = await _read(
          root: capture.root,
          book: capture.book,
          chapter: capture.chapter,
          automaticSlot: i,
        );
        if (oldest == null || copy.capturedAt.isBefore(oldest.capturedAt)) {
          oldest = copy;
        }
        if (latest == null || copy.capturedAt.isAfter(latest.capturedAt)) {
          latest = copy;
        }
      }
      if (latest?.body == capture.body &&
          latest?.baselineSha256 == capture.baselineSha256) {
        return latest!;
      }
      slot ??= oldest?.automaticSlot;
      if (slot == null) throw const FileSystemException('没有可轮换的自动副本位置');
    }
    final now = DateTime.now().toUtc();
    final suffix =
        List.generate(
          16,
          (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
    final id = '${now.microsecondsSinceEpoch}-$suffix';
    final hash = sha256.convert(utf8.encode(capture.body)).toString();
    final file = File('${dir.path}${Platform.pathSeparator}${slot ?? id}.json');
    final document = jsonEncode({
      'schema_version': 1,
      'id': id,
      'workspace_root': root,
      'book': capture.book,
      'chapter': capture.chapter,
      'baseline_sha256': capture.baselineSha256,
      'body_sha256': hash,
      'body_units': capture.body.length,
      'unit': 'utf-16',
      'captured_at_utc': now.toIso8601String(),
      'body': capture.body,
    });
    if (automatic) {
      await SafeFileWriter.writeText(file.path, document);
    } else {
      await file.create(exclusive: true);
      await file.writeAsString(document, flush: true);
    }
    final checked = await read(
      root: capture.root,
      book: capture.book,
      chapter: capture.chapter,
      id: id,
      automaticSlot: slot,
    );
    if (checked.body != capture.body ||
        checked.baselineSha256 != capture.baselineSha256) {
      throw const FormatException('未能核实保留的正文');
    }
    return checked;
  }

  static Future<RetainedChapterDraft> read({
    required String root,
    required String book,
    required String chapter,
    required String id,
    int? automaticSlot,
  }) => _read(
    root: root,
    book: book,
    chapter: chapter,
    id: id,
    automaticSlot: automaticSlot,
  );

  static Future<RetainedChapterDraft> _read({
    required String root,
    required String book,
    required String chapter,
    String? id,
    int? automaticSlot,
  }) async {
    if ((id != null && !_id.hasMatch(id)) ||
        (automaticSlot != null &&
            (automaticSlot < 0 || automaticSlot >= automaticLimit)) ||
        (id == null && automaticSlot == null)) {
      throw const FormatException('草稿编号无效');
    }
    final dir = await _directory(
      root,
      book,
      chapter,
      automatic: automaticSlot != null,
    );
    if (dir == null) throw const FileSystemException('没有本机草稿');
    final file = File(
      '${dir.path}${Platform.pathSeparator}${automaticSlot ?? id}.json',
    );
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.resolveSymbolicLinks() != file.path ||
        await file.length() > _maxBytes) {
      throw const FormatException('草稿不是完整的普通文件');
    }
    // Limit the actual read too, even if the file grew after the length check.
    final bytes = <int>[];
    await for (final chunk in file.openRead()) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBytes) throw const FormatException('草稿文件过长');
    }
    final data = jsonDecode(utf8.decode(bytes));
    final canonicalRoot = await Directory(root).resolveSymbolicLinks();
    const keys = {
      'schema_version',
      'id',
      'workspace_root',
      'book',
      'chapter',
      'baseline_sha256',
      'body_sha256',
      'body_units',
      'unit',
      'captured_at_utc',
      'body',
    };
    if (data is! Map<String, dynamic> ||
        data.length != keys.length ||
        !keys.every(data.containsKey) ||
        data['schema_version'] != 1 ||
        data['id'] is! String ||
        !_id.hasMatch(data['id'] as String) ||
        (id != null && data['id'] != id) ||
        data['workspace_root'] != canonicalRoot ||
        data['book'] != book ||
        data['chapter'] != chapter ||
        data['unit'] != 'utf-16' ||
        data['body'] is! String ||
        data['body_units'] is! int ||
        data['body_sha256'] is! String ||
        !_hash.hasMatch(data['body_sha256'] as String) ||
        (data['baseline_sha256'] != null &&
            (data['baseline_sha256'] is! String ||
                !_hash.hasMatch(data['baseline_sha256'] as String))) ||
        data['captured_at_utc'] is! String) {
      throw const FormatException('草稿身份或结构校验失败');
    }
    final body = data['body'] as String;
    final time = DateTime.tryParse(data['captured_at_utc'] as String);
    if (!_validText(body) ||
        body.length != data['body_units'] ||
        sha256.convert(utf8.encode(body)).toString() != data['body_sha256'] ||
        time == null ||
        !time.isUtc ||
        time.microsecondsSinceEpoch.toString() !=
            (data['id'] as String).split('-').first) {
      throw const FormatException('草稿正文或时间校验失败');
    }
    if ((await _directory(
              root,
              book,
              chapter,
              automatic: automaticSlot != null,
            ))?.path !=
            dir.path ||
        await Directory(root).resolveSymbolicLinks() != canonicalRoot) {
      throw const FileSystemException('草稿目录已变化');
    }
    return RetainedChapterDraft(
      id: data['id'] as String,
      body: body,
      bodySha256: data['body_sha256'] as String,
      baselineSha256: data['baseline_sha256'] as String?,
      capturedAt: time,
      automaticSlot: automaticSlot,
    );
  }

  static Future<ChapterDraftPage> list({
    required String root,
    required String book,
    required String chapter,
  }) async {
    final dir = await _directory(root, book, chapter);
    if (dir == null) return const ChapterDraftPage([]);
    final ids = <String>[];
    var scanned = 0, invalid = 0;
    var limited = false;
    await for (final entity in dir.list(followLinks: false)) {
      if (++scanned > 200) {
        limited = true;
        break;
      }
      final name = entity.path.split(Platform.pathSeparator).last;
      if (name == 'automatic') continue;
      if (!name.endsWith('.json') ||
          !_id.hasMatch(name.substring(0, name.length - 5))) {
        invalid++;
        continue;
      }
      ids.add(name.substring(0, name.length - 5));
    }
    ids.sort((a, b) => b.compareTo(a));
    if (ids.length > 20) limited = true;
    final drafts = <RetainedChapterDraft>[];
    for (final id in ids.take(20)) {
      try {
        drafts.add(
          await read(root: root, book: book, chapter: chapter, id: id),
        );
      } catch (_) {
        invalid++;
      }
    }
    try {
      final auto = await _directory(root, book, chapter, automatic: true);
      if (auto != null) {
        var scannedAutomatic = 0;
        final slots = {for (var i = 0; i < automaticLimit; i++) '$i.json'};
        await for (final entity in auto.list(followLinks: false)) {
          if (++scannedAutomatic > 20) {
            limited = true;
            break;
          }
          if (!slots.contains(entity.path.split(Platform.pathSeparator).last)) {
            invalid++;
          }
        }
        for (var slot = 0; slot < automaticLimit; slot++) {
          if (await FileSystemEntity.type(
                '${auto.path}${Platform.pathSeparator}$slot.json',
                followLinks: false,
              ) ==
              FileSystemEntityType.notFound) {
            continue;
          }
          try {
            drafts.add(
              await _read(
                root: root,
                book: book,
                chapter: chapter,
                automaticSlot: slot,
              ),
            );
          } catch (_) {
            invalid++;
          }
        }
      }
    } catch (_) {
      invalid++;
    }
    drafts.sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    if (drafts.length > 20) limited = true;
    return ChapterDraftPage(
      List.unmodifiable(drafts.take(20)),
      limited: limited,
      invalid: invalid,
    );
  }
}
