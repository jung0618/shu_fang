import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/chapter_draft_comparison.dart';
import 'package:shufang_flutter/services/chapter_draft_store.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/store/local_data_source.dart';
import 'package:shufang_flutter/widgets/chapter_draft_history.dart';

void main() {
  late Directory root;
  late File chapter;
  late ChapterAddress address;
  late ChapterSaveQueue queue;
  final comparisons = <ChapterDraftComparison>[];
  const base = '\ufeff合成原稿\r\n';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('shufang-draft-comparison-');
    localDataSource.selectWorkspace(root.path, isPrimary: true);
    address = ChapterAddress(root.path, '合成作品', '第一章');
    chapter = File('${root.path}/books/合成作品/chapters/第一章.md');
    await chapter.parent.create(recursive: true);
    await chapter.writeAsString(base);
    queue = ChapterSaveQueue();
  });
  tearDown(() async {
    for (final comparison in comparisons) {
      comparison.dispose();
    }
    comparisons.clear();
    await queue.flushAll(); // Finish any writes before removing the fixture.
    queue.dispose();
    localDataSource.clearUser();
    await root.delete(recursive: true); // Dedicated generated test fixture.
  });

  Future<RetainedChapterDraft> keep(String body, {bool unknown = false}) async {
    await queue.load(address);
    return ChapterDraftStore.retain(
      ChapterDraftCapture(
        root: address.root,
        book: address.book,
        chapter: address.chapter,
        body: body,
        baselineSha256:
            unknown ? null : queue.captureDraft(address)!.baselineSha256,
        revision: 0,
      ),
    );
  }

  ChapterDraftComparison compare(
    RetainedChapterDraft entry, {
    Future<String?> Function(ChapterAddress)? diskReader,
    ChapterAddress? target,
  }) {
    final result = ChapterDraftComparison(
      queue: queue,
      address: target ?? address,
      entry: entry,
      diskReader: diskReader,
    );
    comparisons.add(result);
    return result;
  }

  Future<Map<String, String>> fingerprints() async => {
    for (final file
        in await root
            .list(recursive: true)
            .where((e) => e is File)
            .cast<File>()
            .toList())
      file.path: sha256.convert(await file.readAsBytes()).toString(),
  };

  test(
    'compares exact Unicode and raw disk baseline without writes or conflict resolution',
    () async {
      final entry = await keep('  合成😀旧稿\r\n末尾');
      queue.stage(address, '  合成😁新稿\r\n末尾');
      await chapter.writeAsString('外部正文');
      expect(await queue.flush(address), isFalse);
      final before = await fingerprints();
      final capture = queue.captureDraft(address)!;
      final comparison = compare(entry);
      await comparison.load();
      final diff = comparison.difference!;
      expect(diff.prefix + diff.removed + diff.suffix, capture.body);
      expect(diff.prefix + diff.added + diff.suffix, entry.body);
      expect(diff.removed, startsWith('😁'));
      expect(diff.added, startsWith('😀'));
      expect(
        comparison.diskSha256,
        sha256.convert(utf8.encode('外部正文')).toString(),
      );
      expect(
        comparison.current!.baselineSha256,
        sha256.convert(utf8.encode(base)).toString(),
      );
      expect(queue.captureDraft(address)!.body, capture.body);
      expect(
        queue.captureDraft(address)!.baselineSha256,
        capture.baselineSha256,
      );
      expect(queue.problemFor(address), ChapterSaveProblem.diskChanged);
      expect(await fingerprints(), before);
    },
  );

  test('empty selected body and unknown baseline remain explicit', () async {
    final comparison = compare(await keep('', unknown: true));
    await comparison.load();
    expect(comparison.selected!.body, '');
    expect(comparison.selected!.baselineSha256, isNull);
    expect(comparison.difference!.added, '');
    expect(comparison.diskSha256, sha256.convert(utf8.encode(base)).toString());
  });

  test(
    'missing or oversized disk is unknown while verified copy remains comparable',
    () async {
      final entry = await keep('草稿');
      await chapter.rename('${chapter.path}.fixture');
      final missing = compare(entry);
      await missing.load();
      expect(missing.difference, isNotNull);
      expect(missing.diskSha256, isNull);
      await chapter.writeAsBytes(List.filled(4 * 1024 * 1024 + 1, 65));
      final large = compare(entry);
      await large.load();
      expect(large.difference, isNotNull);
      expect(large.diskSha256, isNull);
    },
  );

  test('same body may compare equal without granting save authority', () async {
    final comparison = compare(await keep('合成原稿\r\n'));
    await comparison.load();
    expect(comparison.difference!.removed, isEmpty);
    expect(comparison.difference!.added, isEmpty);
    expect(queue.statusFor(address).name, 'idle');
  });

  test(
    'changed-back edits permanently invalidate an opened comparison',
    () async {
      final comparison = compare(await keep('草稿'));
      await comparison.load();
      final original = queue.draftFor(address)!;
      queue.stage(address, '临时输入');
      queue.stage(address, original);
      await Future<void>.delayed(Duration.zero);
      expect(comparison.stale, isTrue);
      expect(comparison.difference, isNull);
      await comparison.load();
      expect(comparison.difference, isNull);
    },
  );

  test('saving a new baseline invalidates the old observation', () async {
    final entry = await keep('草稿');
    queue.stage(address, '当前编辑稿');
    final comparison = compare(entry);
    await comparison.load();
    expect(await queue.flush(address), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(comparison.stale, isTrue);
    expect(comparison.selected, isNull);
  });

  test('same workspace reselection discards late disk results', () async {
    final disk = Completer<String?>();
    final entered = Completer<void>();
    final comparison = compare(
      await keep('草稿'),
      diskReader: (_) {
        entered.complete();
        return disk.future;
      },
    );
    final loading = comparison.load();
    await entered.future;
    localDataSource.selectWorkspace(root.path, isPrimary: true);
    disk.complete('a' * 64);
    await loading;
    expect(comparison.stale, isTrue);
    expect(comparison.difference, isNull);
    expect(comparison.diskSha256, isNull);
  });

  test('edits during disk read cannot expose a late preview', () async {
    final disk = Completer<String?>();
    final entered = Completer<void>();
    final comparison = compare(
      await keep('草稿'),
      diskReader: (_) {
        entered.complete();
        return disk.future;
      },
    );
    final loading = comparison.load();
    await entered.future;
    queue.stage(address, '后来输入');
    disk.complete(null);
    await loading;
    expect(comparison.stale, isTrue);
    expect(comparison.difference, isNull);
  });

  test('rotated automatic identity is reread and rejected', () async {
    await queue.load(address);
    ChapterDraftCapture capture(String body) => ChapterDraftCapture(
      root: root.path,
      book: address.book,
      chapter: address.chapter,
      body: body,
      baselineSha256: queue.captureDraft(address)!.baselineSha256,
      revision: 0,
    );
    final old = await ChapterDraftStore.retainAutomatic(capture('旧位置'));
    for (var i = 0; i < 5; i++) {
      await ChapterDraftStore.retainAutomatic(capture('新正文$i'));
    }
    final comparison = compare(old);
    await comparison.load();
    expect(comparison.error, isNotNull);
    expect(comparison.selected, isNull);
    expect(comparison.difference, isNull);
  });

  test(
    'unloaded or oversized current draft cannot be presented as a comparison',
    () async {
      final entry = await keep('草稿');
      final absent = compare(
        entry,
        target: ChapterAddress(root.path, address.book, '第二章'),
      );
      await absent.load();
      expect(absent.error, isNotNull);
      queue.stage(address, 'x' * (ChapterDraftStore.maxUnits + 1));
      final large = compare(entry);
      await large.load();
      expect(large.error, isNotNull);
      expect(large.difference, isNull);
    },
  );

  test('disposal detaches listeners and ignores pending I/O', () async {
    final disk = Completer<String?>();
    final entered = Completer<void>();
    final comparison = compare(
      await keep('草稿'),
      diskReader: (_) {
        entered.complete();
        return disk.future;
      },
    );
    final loading = comparison.load();
    await entered.future;
    comparison.dispose();
    comparisons.remove(comparison);
    queue.stage(address, '新文字');
    localDataSource.clearUser();
    disk.complete(null);
    await loading;
    expect(comparison.difference, isNull);
  });

  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 500; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) return;
    }
    fail('Synthetic local I/O did not settle');
  }

  testWidgets('history explicitly opens comparison and hides stale differences', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final entry = await keep('副本里的合成文字');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChapterDraftHistory(address: address, queue: queue),
          ),
        ),
      );
      await settleIo(tester);
      await tester.tap(find.textContaining('${entry.capturedAt.toLocal()}'));
      await settleIo(tester);
      expect(find.text('草稿差异预览'), findsNothing);
      await tester.ensureVisible(find.text('与当前正文比较'));
      await tester.tap(find.text('与当前正文比较'));
      await settleIo(tester);
      expect(find.text('所选草稿中的变化段'), findsOneWidget);
      queue.stage(address, '继续输入');
      await settleIo(tester);
      expect(find.text('正文、加载版本或工作区已变化，旧比较已失效。请收起后重新比较。'), findsOneWidget);
      expect(find.text('所选草稿中的变化段'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      queue
          .dispose(); // Cancel fixture timers before the widget harness checks them.
      queue = ChapterSaveQueue();
    });
  });
}
