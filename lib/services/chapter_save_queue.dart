import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import '../store/local_data_source.dart';
import '../store/models.dart' show SaveStatus;
import 'safe_file_writer.dart';
import 'chapter_draft_store.dart';

enum ChapterSaveProblem { diskChanged, baselineMissing, unavailable }

enum AutomaticDraftStatus { none, pending, writing, retained, failed }

/// An immutable address, captured before asynchronous work or navigation.
@immutable
class ChapterAddress {
  final String root;
  final String book;
  final String chapter;
  const ChapterAddress(this.root, this.book, this.chapter);

  @override
  bool operator ==(Object other) =>
      other is ChapterAddress &&
      root == other.root &&
      book == other.book &&
      chapter == other.chapter;
  @override
  int get hashCode => Object.hash(root, book, chapter);
}

/// Process-local receipt. A later save cannot acknowledge a skipped revision.
final class ChapterSaveReceipt {
  ChapterSaveReceipt._();
  bool _saved = false;
  bool get saved => _saved;
}

class _Draft {
  ChapterSaveReceipt receipt = ChapterSaveReceipt._();
  String text;
  int revision = 0;
  int savedRevision = -1;
  SaveStatus status = SaveStatus.unsaved;
  Timer? timer;
  Future<bool>? running;
  String? expectedSha256;
  ChapterSaveProblem? problem;
  Timer? automaticTimer, automaticDeadline;
  Future<bool>? automaticRunning;
  int? automaticRevision, automaticFailedRevision;
  bool automaticRequested = false;
  _Draft(this.text);

  _Draft.loaded(TextFileSnapshot snapshot)
    : text = snapshot.text,
      expectedSha256 = snapshot.sha256Hex,
      savedRevision = 0,
      status = SaveStatus.idle {
    receipt._saved = true;
  }
}

/// Owns drafts independently of editor widgets. Failed writes remain retryable;
/// switching a tab cannot redirect a pending write to another chapter.
class ChapterSaveQueue extends ChangeNotifier {
  final Duration automaticDelay;
  final Duration automaticMaxWait;
  final Future<RetainedChapterDraft> Function(ChapterDraftCapture)
  _retainAutomatic;
  ChapterSaveQueue({
    this.automaticDelay = const Duration(seconds: 3),
    this.automaticMaxWait = const Duration(seconds: 15),
    Future<RetainedChapterDraft> Function(ChapterDraftCapture)?
    automaticRetainer,
  }) : _retainAutomatic =
           automaticRetainer ?? ChapterDraftStore.retainAutomatic;
  final Map<ChapterAddress, _Draft> _drafts = {};
  final Map<Object, Future<bool> Function()> _flushers = {};
  bool _disposed = false;
  bool _notificationPending = false;

  String? draftFor(ChapterAddress address) => _drafts[address]?.text;
  ChapterSaveReceipt? receiptFor(ChapterAddress address) =>
      _drafts[address]?.receipt;
  SaveStatus statusFor(ChapterAddress address) =>
      _drafts[address]?.status ?? SaveStatus.idle;
  ChapterSaveProblem? problemFor(ChapterAddress address) =>
      _drafts[address]?.problem;
  bool isWriting(ChapterAddress address) => _drafts[address]?.running != null;

  AutomaticDraftStatus automaticStatusFor(ChapterAddress address) {
    final draft = _drafts[address];
    if (draft == null || !draft.automaticRequested) {
      return AutomaticDraftStatus.none;
    }
    if (draft.automaticRunning != null) return AutomaticDraftStatus.writing;
    if (draft.automaticRevision == draft.revision) {
      return AutomaticDraftStatus.retained;
    }
    if (draft.automaticFailedRevision == draft.revision) {
      return AutomaticDraftStatus.failed;
    }
    return AutomaticDraftStatus.pending;
  }

  void _scheduleAutomatic(ChapterAddress address, _Draft draft) {
    if (_disposed ||
        draft.automaticFailedRevision == draft.revision ||
        draft.automaticRevision == draft.revision) {
      return;
    }
    draft.automaticTimer?.cancel();
    draft.automaticTimer = Timer(
      automaticDelay,
      () => flushAutomaticDraft(address),
    );
    draft.automaticDeadline ??= Timer(
      automaticMaxWait,
      () => flushAutomaticDraft(address),
    );
  }

  /// A failure is not retried for the same revision. New edits schedule a new
  /// capture; explicit manual retention remains separate and immutable.
  Future<bool> flushAutomaticDraft(ChapterAddress address) {
    final draft = _drafts[address];
    if (draft == null || !draft.automaticRequested) return Future.value(true);
    draft.automaticTimer?.cancel();
    draft.automaticTimer = null;
    draft.automaticDeadline?.cancel();
    draft.automaticDeadline = null;
    if (draft.automaticRunning != null) return draft.automaticRunning!;
    if (draft.automaticRevision == draft.revision) return Future.value(true);
    if (_disposed || draft.automaticFailedRevision == draft.revision) {
      return Future.value(false);
    }
    final capture = captureDraft(address)!;
    final operation = _preserveAutomatic(draft, capture);
    draft.automaticRunning = operation;
    _changed();
    operation.then((_) {
      draft.automaticRunning = null;
      if (draft.revision != capture.revision) {
        _scheduleAutomatic(address, draft);
      }
      _changed();
    });
    return operation;
  }

  Future<bool> _preserveAutomatic(
    _Draft draft,
    ChapterDraftCapture capture,
  ) async {
    try {
      await _retainAutomatic(capture);
      draft.automaticRevision = capture.revision;
      draft.automaticFailedRevision = null;
      return true;
    } catch (_) {
      draft.automaticFailedRevision = capture.revision;
      return false;
    }
  }

  /// A frozen copy for explicit retention; it cannot advance the save baseline.
  ChapterDraftCapture? captureDraft(ChapterAddress address) {
    final draft = _drafts[address];
    if (draft == null) return null;
    return ChapterDraftCapture(
      root: address.root,
      book: address.book,
      chapter: address.chapter,
      body: draft.text,
      baselineSha256: draft.expectedSha256,
      revision: draft.revision,
    );
  }

  /// A second read cannot silently rebase an open or unsaved editor. Competing
  /// loads use the first accepted snapshot; a late read never replaces a draft.
  Future<String?> load(ChapterAddress address) async {
    final existing = _drafts[address];
    if (existing != null) return existing.text;
    final snapshot = await localDataSource.readChapterSnapshot(
      address.book,
      address.chapter,
      rootOverride: address.root,
    );
    final current = _drafts[address];
    if (current != null) return current.text;
    if (snapshot == null || _disposed) return null;
    return (_drafts[address] = _Draft.loaded(snapshot)).text;
  }

  void stage(ChapterAddress address, String text) {
    if (_disposed) return;
    final isNew = !_drafts.containsKey(address);
    final draft = _drafts.putIfAbsent(address, () => _Draft(text));
    final changed = isNew || draft.text != text;
    if (draft.text != text) {
      draft.text = text;
      draft.revision++;
      draft.receipt = ChapterSaveReceipt._();
    }
    draft.status =
        draft.problem != null
            ? SaveStatus.error
            : draft.savedRevision == draft.revision
            ? SaveStatus.saved
            : SaveStatus.unsaved;
    draft.timer?.cancel();
    if (draft.problem == null) {
      draft.timer = Timer(const Duration(seconds: 2), () {
        flush(address);
      });
    }
    if (changed) {
      draft.automaticRequested = true;
      _scheduleAutomatic(address, draft);
    }
    _changed();
  }

  Future<bool> flush(ChapterAddress address) {
    final draft = _drafts[address];
    if (draft == null) return Future.value(true);
    draft.timer?.cancel();
    if (draft.running != null) return draft.running!;
    if (draft.savedRevision == draft.revision) return Future.value(true);
    // Conflicts and unknown bases stay blocked even if disk later changes back.
    if (draft.problem == ChapterSaveProblem.diskChanged ||
        draft.problem == ChapterSaveProblem.baselineMissing) {
      return Future.value(false);
    }
    final operation = _write(address, draft);
    draft.running = operation;
    operation.then((_) {
      draft.running = null;
    });
    return operation;
  }

  Future<bool> _write(ChapterAddress address, _Draft draft) async {
    if (draft.expectedSha256 == null) {
      draft.problem = ChapterSaveProblem.baselineMissing;
      draft.status = SaveStatus.error;
      _changed();
      return false;
    }
    while (draft.savedRevision != draft.revision) {
      final revision = draft.revision;
      final receipt = draft.receipt;
      final text = draft.text;
      draft.status = SaveStatus.saving;
      _changed();
      bool ok;
      try {
        ok = await localDataSource.writeChapter(
          address.book,
          address.chapter,
          text,
          expectedSha256: draft.expectedSha256!,
          rootOverride: address.root,
        );
      } on FileVersionConflict {
        draft.problem = ChapterSaveProblem.diskChanged;
        ok = false;
      } catch (_) {
        ok = false;
      }
      if (!ok) {
        draft.problem ??= ChapterSaveProblem.unavailable;
        draft.status = SaveStatus.error;
        _changed();
        return false;
      }
      draft.problem = null;
      draft.expectedSha256 = sha256.convert(utf8.encode(text)).toString();
      draft.savedRevision = revision;
      receipt._saved = true;
    }
    draft.status = SaveStatus.saved;
    _changed();
    return true;
  }

  Future<bool> flushAll() async {
    final results = await Future.wait([
      ..._drafts.keys.toList().map(flush),
      ..._flushers.values.toList().map((flush) => flush()),
    ]);
    final copies = <bool>[];
    for (final address in _drafts.keys.toList()) {
      var ok = await flushAutomaticDraft(address);
      final draft = _drafts[address];
      // Include edits made while an older capture was finishing.
      while (ok &&
          draft != null &&
          draft.automaticRequested &&
          draft.automaticRevision != draft.revision &&
          !_disposed) {
        ok = await flushAutomaticDraft(address);
      }
      copies.add(ok);
    }
    return results.every((ok) => ok) && copies.every((ok) => ok);
  }

  void registerFlusher(Object owner, Future<bool> Function() flush) {
    _flushers[owner] = flush;
  }

  void unregisterFlusher(Object owner) => _flushers.remove(owner);

  /// Reopening a saved directory should read current disk content. Failed or
  /// active drafts remain available; this never discards an unsaved revision.
  void releaseSavedDrafts() {
    _drafts.removeWhere((address, draft) {
      if (draft.running != null ||
          draft.savedRevision != draft.revision ||
          draft.automaticRunning != null ||
          (draft.automaticRequested &&
              draft.automaticRevision != draft.revision)) {
        return false;
      }
      draft.timer?.cancel();
      draft.automaticTimer?.cancel();
      draft.automaticDeadline?.cancel();
      return true;
    });
    _changed();
  }

  void _changed() {
    // Widgets may request a flush during disposal. Notify after that frame's
    // synchronous work, never mutate provider listeners during a build.
    if (_notificationPending || _disposed) return;
    _notificationPending = true;
    scheduleMicrotask(() {
      _notificationPending = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    for (final draft in _drafts.values) {
      draft.timer?.cancel();
      draft.automaticTimer?.cancel();
      draft.automaticDeadline?.cancel();
    }
    super.dispose();
  }
}

final chapterSaveQueue = ChapterSaveQueue();
