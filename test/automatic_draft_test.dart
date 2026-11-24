import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/chapter_draft_store.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/store/editor_store.dart';
import 'package:shufang_flutter/widgets/chapter_save_notice.dart';
import 'package:shufang_flutter/widgets/chapter_draft_history.dart';

void main() {
  late Directory root;
  late ChapterAddress address;
  ChapterDraftCapture capture(String text) => ChapterDraftCapture(
    root: root.path,
    book: address.book,
    chapter: address.chapter,
    body: text,
    baselineSha256: null,
    revision: 1,
  );
  Future<ChapterDraftPage> list() => ChapterDraftStore.list(
    root: root.path,
    book: address.book,
    chapter: address.chapter,
  );
  Future<RetainedChapterDraft> read(RetainedChapterDraft copy) =>
      ChapterDraftStore.read(
        root: root.path,
        book: address.book,
        chapter: address.chapter,
        id: copy.id,
        automaticSlot: copy.automaticSlot,
      );
  RetainedChapterDraft reply(ChapterDraftCapture c) => RetainedChapterDraft(
    id: 'synthetic',
    body: c.body,
    bodySha256: sha256.convert(utf8.encode(c.body)).toString(),
    baselineSha256: c.baselineSha256,
    capturedAt: DateTime.utc(2026),
    automaticSlot: 0,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('shufang-auto-draft-');
    address = ChapterAddress(root.path, '合成作品', '第一章');
  });
  tearDown(() async {
    await root.delete(recursive: true); // Dedicated generated test directory.
  });

  test(
    'automatic slots rotate at five without changing manual copies',
    () async {
      final manual = await ChapterDraftStore.retain(capture('手动副本😀'));
      final first = await ChapterDraftStore.retainAutomatic(capture('自动副本0'));
      for (var i = 1; i < 9; i++) {
        await ChapterDraftStore.retainAutomatic(capture('自动副本$i'));
      }
      final page = await list();
      expect(page.drafts.where((d) => d.automaticSlot != null).length, 5);
      expect(page.drafts.first.body, '自动副本8');
      expect((await read(manual)).body, '手动副本😀');
      expect(
        (await root
                .list(recursive: true)
                .where((e) => e.path.endsWith('.json'))
                .toList())
            .length,
        6,
      );
      await expectLater(read(first), throwsFormatException);
    },
  );

  test('identical automatic captures reuse the verified latest copy', () async {
    final a = await ChapterDraftStore.retainAutomatic(capture('相同正文'));
    final b = await ChapterDraftStore.retainAutomatic(capture('相同正文'));
    expect(a.id, b.id);
    expect((await list()).drafts.length, 1);
  });

  test(
    'empty automatic copy and unknown baseline survive verification',
    () async {
      final copy = await ChapterDraftStore.retainAutomatic(capture(''));
      final checked = await read(copy);
      expect(checked.body, '');
      expect(checked.baselineSha256, isNull);
      expect(checked.automaticSlot, 0);
    },
  );

  test('concurrent automatic calls remain within the slot limit', () async {
    await Future.wait(
      List.generate(
        12,
        (i) => ChapterDraftStore.retainAutomatic(capture('并发 $i')),
      ),
    );
    final page = await list();
    expect(page.drafts.length, 5);
    expect(page.invalid, 0);
    expect(page.drafts.first.body, '并发 11');
  });

  test(
    'damaged automatic slot blocks rotation and leaves manual path usable',
    () async {
      await ChapterDraftStore.retainAutomatic(capture('自动正文'));
      final slot =
          (await root
                      .list(recursive: true)
                      .where((e) => e.path.endsWith('0.json'))
                      .toList())
                  .single
              as File;
      await slot.writeAsString('{partial');
      await expectLater(
        ChapterDraftStore.retainAutomatic(capture('新正文')),
        throwsFormatException,
      );
      expect(await slot.readAsString(), '{partial');
      await ChapterDraftStore.retain(capture('手动抢救'));
      final page = await list();
      expect(page.drafts.single.body, '手动抢救');
      expect(page.invalid, 1);
    },
  );

  test(
    'unfinished automatic write stops later allocation without erasing evidence',
    () async {
      await ChapterDraftStore.retainAutomatic(capture('完整旧副本'));
      final slot =
          (await root
                      .list(recursive: true)
                      .where((e) => e.path.endsWith('0.json'))
                      .toList())
                  .single
              as File;
      final partial = File('${slot.path}.writing-synthetic');
      await partial.writeAsString('未决数据');
      await expectLater(
        ChapterDraftStore.retainAutomatic(capture('新输入')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await partial.readAsString(), '未决数据');
      expect((await list()).drafts.single.body, '完整旧副本');
      expect((await list()).invalid, 1);
    },
  );

  test(
    'fresh queue reads disk while automatic copy remains separately recoverable',
    () async {
      final file = File('${root.path}/books/合成作品/chapters/第一章.md');
      await file.parent.create(recursive: true);
      await file.writeAsString('原始磁盘');
      final queue = ChapterSaveQueue();
      final fresh = ChapterSaveQueue();
      try {
        await queue.load(address);
        queue.stage(address, '待保留的改稿😀');
        await file.writeAsString('外部磁盘');
        expect(await queue.flush(address), isFalse);
        expect(await queue.flushAutomaticDraft(address), isTrue);
        expect(queue.problemFor(address), ChapterSaveProblem.diskChanged);
        expect(
          queue.automaticStatusFor(address),
          AutomaticDraftStatus.retained,
        );
        expect(await fresh.load(address), '外部磁盘');
        expect((await list()).drafts.single.body, '待保留的改稿😀');
        expect(await file.readAsString(), '外部磁盘');
      } finally {
        queue.dispose();
        fresh.dispose();
      }
    },
  );

  test(
    'flushAll preserves pending copies but does not excuse an unknown chapter baseline',
    () async {
      final queue = ChapterSaveQueue();
      try {
        queue.stage(address, '退出前的合成稿');
        expect(await queue.flushAll(), isFalse);
        expect((await list()).drafts.single.body, '退出前的合成稿');
        expect(queue.problemFor(address), ChapterSaveProblem.baselineMissing);
      } finally {
        queue.dispose();
      }
    },
  );

  test(
    'same failed revision is not retried; a new edit can make a new attempt',
    () async {
      var attempts = 0;
      final queue = ChapterSaveQueue(
        automaticRetainer: (c) async {
          attempts++;
          throw const FileSystemException('synthetic disk failure');
        },
      );
      try {
        queue.stage(address, '版本1');
        expect(await queue.flushAutomaticDraft(address), isFalse);
        expect(await queue.flushAutomaticDraft(address), isFalse);
        expect(await queue.flushAll(), isFalse);
        queue.stage(address, '版本1');
        expect(attempts, 1);
        expect(queue.automaticStatusFor(address), AutomaticDraftStatus.failed);
        queue.stage(address, '版本2');
        expect(await queue.flushAutomaticDraft(address), isFalse);
        expect(attempts, 2);
        expect(queue.draftFor(address), '版本2');
      } finally {
        queue.dispose();
      }
    },
  );

  test(
    'late copy completion cannot mark a newer revision as retained',
    () async {
      final pending = Completer<RetainedChapterDraft>();
      late ChapterDraftCapture frozen;
      final queue = ChapterSaveQueue(
        automaticRetainer: (c) {
          frozen = c;
          return pending.future;
        },
      );
      try {
        queue.stage(address, '冻结版本');
        final saving = queue.flushAutomaticDraft(address);
        queue.stage(address, '之后输入');
        pending.complete(reply(frozen));
        expect(await saving, isTrue);
        expect(queue.automaticStatusFor(address), AutomaticDraftStatus.pending);
        expect(frozen.body, '冻结版本');
        expect(queue.draftFor(address), '之后输入');
      } finally {
        queue.dispose();
      }
    },
  );

  test(
    'normal saved draft waits for automatic retention before release',
    () async {
      final file = File('${root.path}/books/合成作品/chapters/第一章.md');
      await file.parent.create(recursive: true);
      await file.writeAsString('初稿');
      final queue = ChapterSaveQueue();
      try {
        await queue.load(address);
        queue.stage(address, '已保存正文');
        expect(await queue.flush(address), isTrue);
        queue.releaseSavedDrafts();
        expect(queue.draftFor(address), '已保存正文');
        expect(await queue.flushAutomaticDraft(address), isTrue);
        queue.releaseSavedDrafts();
        expect(queue.draftFor(address), isNull);
      } finally {
        queue.dispose();
      }
    },
  );

  testWidgets(
    'continuous typing has a deadline; disposal cancels future captures',
    (tester) async {
      final captures = <String>[];
      final queue = ChapterSaveQueue(
        automaticDelay: const Duration(seconds: 10),
        automaticMaxWait: const Duration(seconds: 3),
        automaticRetainer: (c) async {
          captures.add(c.body);
          return reply(c);
        },
      );
      queue.stage(address, '一');
      await tester.pump(const Duration(seconds: 1));
      queue.stage(address, '二');
      await tester.pump(const Duration(seconds: 1));
      queue.stage(address, '三');
      await tester.pump(const Duration(seconds: 1));
      expect(captures, ['三']);
      expect(queue.automaticStatusFor(address), AutomaticDraftStatus.retained);
      queue.stage(address, '未保留的新输入');
      queue.dispose();
      await tester.pump(const Duration(seconds: 20));
      expect(captures, ['三']);
    },
  );

  testWidgets('default debounce captures only the latest idle revision', (
    tester,
  ) async {
    final captures = <String>[];
    final queue = ChapterSaveQueue(
      automaticRetainer: (c) async {
        captures.add(c.body);
        return reply(c);
      },
    );
    try {
      queue.stage(address, '较早输入');
      await tester.pump(const Duration(seconds: 2));
      queue.stage(address, '停笔时的输入');
      await tester.pump(const Duration(seconds: 2));
      expect(captures, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(captures, ['停笔时的输入']);
    } finally {
      queue.dispose();
    }
  });

  testWidgets(
    'notice distinguishes automatic failure from chapter save conflict',
    (tester) async {
      final queue = ChapterSaveQueue(
        automaticRetainer:
            (c) async => throw const FileSystemException('synthetic'),
      );
      queue.stage(address, '合成正文');
      await queue.flush(address);
      await queue.flushAutomaticDraft(address);
      final container = ProviderContainer(
        overrides: [chapterSaveQueueProvider.overrideWith((ref) => queue)],
      );
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(body: ChapterSaveNotice(address: address)),
            ),
          ),
        );
        expect(find.text('本机自动副本未能确认，请手动保留或复制当前文字。'), findsOneWidget);
        expect(find.textContaining('当前文字已保留本机自动副本'), findsNothing);
        expect(queue.problemFor(address), ChapterSaveProblem.baselineMissing);
        await tester.pumpWidget(const SizedBox());
      } finally {
        container.dispose();
        queue.dispose();
      }
    },
  );

  testWidgets(
    'automatic history copies the selected identity and rejects a rotated slot',
    (tester) async {
      final kept =
          (await tester.runAsync(
            () => ChapterDraftStore.retainAutomatic(capture('自动副本待复制😀')),
          ))!;
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      Future<void> withIo(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          for (var i = 0; i < 500; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
            if (find.byType(LinearProgressIndicator).evaluate().isEmpty) return;
          }
          fail('Synthetic I/O did not settle');
        });
        await tester.pump();
      }

      await withIo(
        () => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: ChapterDraftHistory(address: address)),
          ),
        ),
      );
      await withIo(
        () => tester.tap(find.textContaining('${kept.capturedAt.toLocal()}')),
      );
      await tester.ensureVisible(find.text('复制这份草稿'));
      await withIo(() => tester.tap(find.text('复制这份草稿')));
      expect(copied, '自动副本待复制😀');
      await tester.runAsync(() async {
        for (var i = 0; i < 5; i++) {
          await ChapterDraftStore.retainAutomatic(capture('轮换 $i'));
        }
      });
      await withIo(() => tester.tap(find.text('复制这份草稿')));
      expect(copied, '自动副本待复制😀');
      expect(find.text('自动副本待复制😀'), findsNothing);
      expect(find.textContaining('未能核实或复制'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
