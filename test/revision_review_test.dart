import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/services/revision_review.dart';

void main() {
  late Directory root;
  late File file;
  late ChapterAddress address;
  late ChapterSaveQueue queue;
  late RevisionReview review;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('review-');
    file = File('${root.path}/books/合成作品/chapters/第一章.md');
    await file.parent.create(recursive: true);
    await file.writeAsString('甲');
    address = ChapterAddress(root.path, '合成作品', '第一章');
    queue = ChapterSaveQueue();
    review = RevisionReview();
    expect(await queue.load(address), '甲');
  });
  tearDown(() async {
    queue.dispose();
    await root.delete(recursive: true);
  });

  void replace(int slot, String text, {bool resized = false}) {
    final original = queue.draftFor(address)!;
    queue.stage(address, text);
    review.applied(
      slot,
      queue.receiptFor(address),
      original: original,
      proposed: '乙',
      applied: text,
      resized: resized,
    );
  }

  test(
    'save and undo receipts refer to their own versions across slots',
    () async {
      replace(0, '乙');
      expect(review.decision(0), RevisionDecision.unverified);
      expect(review.savedDelta(0), isNull);
      expect(await queue.flush(address), isTrue);
      expect(review.decision(0), RevisionDecision.direct);
      review.toggleDecline(1);
      queue.stage(address, '甲');
      review.undone(0, queue.receiptFor(address));
      expect(review.count(RevisionDecision.direct), 0);
      expect(review.decision(0), RevisionDecision.unverified);
      expect(await queue.flush(address), isTrue);
      expect(review.decision(0), RevisionDecision.undone);
      expect(review.savedDelta(0), isNull);
      expect(await file.readAsString(), '甲');
      expect(review.decision(1), RevisionDecision.declined);
      review.toggleDecline(1);
      expect(review.decision(1), isNull);
    },
  );

  test(
    'coalesced writes never confirm skipped snapshots even after returning to identical text',
    () async {
      replace(0, '乙');
      replace(1, '丙。');
      expect(await queue.flush(address), isTrue);
      expect(review.decision(1), RevisionDecision.edited);
      expect(review.savedDelta(1)!.appliedPunctuationDelta, 1);
      replace(2, '乙', resized: true);
      expect(await queue.flush(address), isTrue);
      expect(review.decision(0), RevisionDecision.unverified);
      expect(review.decision(2), RevisionDecision.resized);
      expect(review.count(RevisionDecision.direct), 0);
    },
  );

  test('conflict stays unverified and is not a rejection', () async {
    replace(0, '乙');
    await file.writeAsString('外部');
    expect(await queue.flush(address), isFalse);
    expect(review.decision(0), RevisionDecision.unverified);
    expect(review.savedDelta(0), isNull);
    expect(review.count(RevisionDecision.declined), 0);
  });
}
