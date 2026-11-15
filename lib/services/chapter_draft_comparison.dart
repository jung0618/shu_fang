import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../store/local_data_source.dart';
import 'chapter_draft_store.dart';
import 'chapter_save_queue.dart';
import 'storage_paths.dart';
import 'writing_candidate.dart' show CandidateDifference;

/// A point-in-time comparison, never an editor replacement or save authority.
class ChapterDraftComparison extends ChangeNotifier {
  final ChapterSaveQueue queue;
  final ChapterAddress address;
  final RetainedChapterDraft entry;
  final ChapterDraftCapture? current;
  final int _session;
  final Future<String?> Function(ChapterAddress) _diskReader;
  bool _disposed = false;
  bool _started = false;
  bool loading = true;
  bool stale = false;
  String? error;
  RetainedChapterDraft? selected;
  CandidateDifference? difference;
  String? diskSha256;
  DateTime? checkedAt;

  ChapterDraftComparison({
    required this.queue,
    required this.address,
    required this.entry,
    @visibleForTesting Future<String?> Function(ChapterAddress)? diskReader,
  }) : current = queue.captureDraft(address),
       _session = localDataSource.sessionRevision,
       _diskReader = diskReader ?? _readDiskSha256 {
    queue.addListener(_check);
    localDataSource.sessionChanges.addListener(_check);
  }

  bool get _isCurrent {
    final now = queue.captureDraft(address);
    return _session == localDataSource.sessionRevision &&
        localDataSource.hasWorkspace &&
        localDataSource.storageRoot == address.root &&
        now?.revision == current?.revision &&
        now?.body == current?.body &&
        now?.baselineSha256 == current?.baselineSha256;
  }

  void _check() {
    if (_disposed || stale || _isCurrent) return;
    stale = true;
    loading = false;
    selected = null;
    difference = null;
    diskSha256 = null;
    checkedAt = null;
    notifyListeners();
  }

  Future<void> load() async {
    if (_started || _disposed) return;
    _started = true;
    _check();
    if (stale) return;
    try {
      if (current == null) throw const FormatException('当前章节尚未加载');
      if (current!.body.length > ChapterDraftStore.maxUnits) {
        throw const FormatException('当前正文过长');
      }
      final draft = await ChapterDraftStore.read(
        root: address.root,
        book: address.book,
        chapter: address.chapter,
        id: entry.id,
        automaticSlot: entry.automaticSlot,
      );
      if (draft.bodySha256 != entry.bodySha256 ||
          draft.baselineSha256 != entry.baselineSha256) {
        throw const FormatException('草稿已变化');
      }
      String? disk;
      try {
        disk = await _diskReader(address);
      } catch (_) {
        // An unavailable disk observation cannot stand in for a known version.
        disk = null;
      }
      if (_disposed) return;
      _check();
      if (stale) return;
      selected = draft;
      difference = CandidateDifference.between(current!.body, draft.body);
      diskSha256 = disk;
      checkedAt = DateTime.now();
    } catch (_) {
      if (_disposed) return;
      _check();
      if (stale) return;
      error = '无法比较：当前正文未加载、过长，或所选副本已轮换、缺失或校验失败。请重新打开核对。';
    }
    loading = false;
    notifyListeners();
  }

  static Future<String?> _readDiskSha256(ChapterAddress address) async {
    if (!StoragePaths.validName(address.book) ||
        !StoragePaths.validName(address.chapter)) {
      return null;
    }
    if (await FileSystemEntity.type(address.root, followLinks: false) !=
        FileSystemEntityType.directory) {
      return null;
    }
    var path = await Directory(address.root).resolveSymbolicLinks();
    for (final part in ['books', address.book, 'chapters']) {
      path = '$path${Platform.pathSeparator}$part';
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.directory ||
          await Directory(path).resolveSymbolicLinks() != path) {
        return null;
      }
    }
    final file = File('$path${Platform.pathSeparator}${address.chapter}.md');
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    const maxBytes = 4 * 1024 * 1024;
    final bytes = await file
        .openRead(0, maxBytes + 1)
        .fold<List<int>>(<int>[], (all, part) => all..addAll(part));
    return bytes.length > maxBytes ? null : sha256.convert(bytes).toString();
  }

  @override
  void dispose() {
    _disposed = true;
    queue.removeListener(_check);
    localDataSource.sessionChanges.removeListener(_check);
    super.dispose();
  }
}
