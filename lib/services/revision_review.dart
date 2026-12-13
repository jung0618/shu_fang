import 'chapter_save_queue.dart';
import 'revision_delta.dart';

enum RevisionDecision { direct, edited, resized, declined, undone, unverified }

/// One strip, one chapter. Slots identify proposals, not separate exposures.
/// Only the latest explicit decision per proposal is counted. A saved snapshot
/// says nothing about what the author kept in subsequent revisions.
final class RevisionReview {
  final _entries =
      <
        int,
        ({
          RevisionDecision kind,
          ChapterSaveReceipt? receipt,
          RevisionDelta? delta,
        })
      >{};

  RevisionDecision? decision(int slot) {
    final entry = _entries[slot];
    if (entry == null) return null;
    if (entry.kind == RevisionDecision.declined) return entry.kind;
    return entry.receipt?.saved == true
        ? entry.kind
        : RevisionDecision.unverified;
  }

  RevisionDelta? savedDelta(int slot) {
    final entry = _entries[slot];
    return entry?.receipt?.saved == true ? entry?.delta : null;
  }

  bool get isEmpty => _entries.isEmpty;
  int count(RevisionDecision kind) =>
      _entries.keys.where((slot) => decision(slot) == kind).length;

  void toggleDecline(int slot) {
    if (decision(slot) == RevisionDecision.declined) {
      _entries.remove(slot);
    } else if (!_entries.containsKey(slot)) {
      _entries[slot] = (
        kind: RevisionDecision.declined,
        receipt: null,
        delta: null,
      );
    }
  }

  void applied(
    int slot,
    ChapterSaveReceipt? receipt, {
    required String original,
    required String proposed,
    required String applied,
    required bool resized,
  }) {
    if (original == applied) return;
    // Large manual selections stay usable without scanning a whole chapter.
    final bounded =
        original.length <= 8192 &&
        proposed.length <= 8192 &&
        applied.length <= 8192;
    _entries[slot] = (
      kind:
          resized
              ? RevisionDecision.resized
              : applied == proposed
              ? RevisionDecision.direct
              : RevisionDecision.edited,
      receipt: receipt,
      delta:
          bounded ? RevisionDelta.compare(original, proposed, applied) : null,
    );
  }

  void undone(int slot, ChapterSaveReceipt? receipt) {
    final previous = _entries[slot];
    if (previous == null ||
        previous.kind == RevisionDecision.declined ||
        previous.kind == RevisionDecision.undone) {
      return;
    }
    _entries[slot] = (
      kind: RevisionDecision.undone,
      receipt: receipt,
      delta: null,
    );
  }
}
