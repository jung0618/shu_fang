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
import 'package:shufang_flutter/widgets/chapter_draft_history.dart';
import 'package:shufang_flutter/widgets/chapter_save_notice.dart';

void main() {
  late Directory root;
  late ChapterAddress address;
  late File chapter;
  late ChapterSaveQueue queue;
  late VoidCallback disposeQueue;
  const base = '\ufeff合成原稿\r\n';
  const draft = '  合成改稿😀\n第二段\r\n';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('shufang-draft-recovery-');
    address = ChapterAddress(root.path, '合成作品', '第一章');
    chapter = File('${root.path}/books/合成作品/chapters/第一章.md');
    await chapter.parent.create(recursive: true);
    await chapter.writeAsString(base);
    queue = ChapterSaveQueue();
    disposeQueue = queue.dispose;
  });
  tearDown(() async {
    disposeQueue();
    await root.delete(recursive: true); // Dedicated generated test directory.
  });
  ChapterDraftCapture capture(String body, {String? baseline}) =>
      ChapterDraftCapture(
        root: root.path,
        book: address.book,
        chapter: address.chapter,
        body: body,
        baselineSha256: baseline,
        revision: 1,
      );
  Future<ChapterDraftPage> list() => ChapterDraftStore.list(
    root: root.path,
    book: address.book,
    chapter: address.chapter,
  );
  Future<File> retainedFile() async =>
      (await root
                  .list(recursive: true)
                  .where((e) => e is File && e.path.endsWith('.json'))
                  .toList())
              .single
          as File;
  Future<RetainedChapterDraft> read(String id) => ChapterDraftStore.read(
    root: root.path,
    book: address.book,
    chapter: address.chapter,
    id: id,
  );
  Future<void> mutate(
    Map<String, dynamic> Function(Map<String, dynamic>) change,
  ) async {
    final file = await retainedFile();
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    await file.writeAsString(jsonEncode(change(data)));
  }

  Future<void> withIo(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    await tester.runAsync(() async {
      await action();
      for (var i = 0; i < 500; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
            find.text('正在保留…').evaluate().isEmpty) {
          return;
        }
      }
      fail('Local synthetic I/O did not settle within the bounded wait');
    });
    await tester.pump();
  }

  test(
    'explicit copy survives a new queue without applying or rebasing',
    () async {
      await queue.load(address);
      queue.stage(address, draft);
      await chapter.writeAsString('外部磁盘正文');
      expect(await queue.flush(address), isFalse);
      final frozen = queue.captureDraft(address)!;
      final kept = await ChapterDraftStore.retain(frozen);
      expect(kept.baselineSha256, sha256.convert(utf8.encode(base)).toString());
      expect(await queue.flush(address), isFalse);
      final fresh = ChapterSaveQueue();
      addTearDown(fresh.dispose);
      expect(await fresh.load(address), '外部磁盘正文');
      expect((await list()).drafts.single.body, draft);
      expect(await fresh.load(address), '外部磁盘正文');
      expect(await chapter.readAsString(), '外部磁盘正文');
      expect(queue.problemFor(address), ChapterSaveProblem.diskChanged);
    },
  );
  test('staging does not synchronously fabricate a retained copy', () async {
    queue.stage(address, draft);
    await queue.flush(address);
    expect((await list()).drafts, isEmpty);
    expect(await Directory('${root.path}/.shufang').exists(), isFalse);
  });
  test('unknown baseline and empty body remain explicit values', () async {
    queue.stage(address, '');
    await queue.flush(address);
    final kept = await ChapterDraftStore.retain(queue.captureDraft(address)!);
    expect(kept.body, '');
    expect(kept.baselineSha256, isNull);
    expect(queue.problemFor(address), ChapterSaveProblem.baselineMissing);
  });
  test('each retention is immutable and uses the captured revision', () async {
    queue.stage(address, draft);
    await queue.flush(address);
    final first = queue.captureDraft(address)!;
    queue.stage(address, '之后输入');
    final kept = await ChapterDraftStore.retain(first);
    final original = await (await retainedFile()).readAsBytes();
    await ChapterDraftStore.retain(queue.captureDraft(address)!);
    expect(
      (await list()).drafts.map((e) => e.body),
      containsAll([draft, '之后输入']),
    );
    expect((await read(kept.id)).body, draft);
    final files =
        await root
            .list(recursive: true)
            .where((e) => e is File && e.path.endsWith('${kept.id}.json'))
            .toList();
    expect(await File(files.single.path).readAsBytes(), original);
  });
  test('workspace and chapter scopes cannot expose another copy', () async {
    final kept = await ChapterDraftStore.retain(capture(draft));
    expect(
      (await ChapterDraftStore.list(
        root: root.path,
        book: address.book,
        chapter: '第二章',
      )).drafts,
      isEmpty,
    );
    final elsewhere = await Directory('${root.path}/other').create();
    expect(
      (await ChapterDraftStore.list(
        root: elsewhere.path,
        book: address.book,
        chapter: address.chapter,
      )).drafts,
      isEmpty,
    );
    await mutate((data) => data..['workspace_root'] = elsewhere.path);
    await expectLater(read(kept.id), throwsFormatException);
    expect((await list()).invalid, 1);
  });
  for (final field in [
    'body',
    'body_sha256',
    'body_units',
    'book',
    'chapter',
    'id',
    'unit',
    'captured_at_utc',
    'baseline_sha256',
  ]) {
    test('rejects changed $field and preserves damaged evidence', () async {
      final kept = await ChapterDraftStore.retain(capture(draft));
      await mutate(
        (data) => data..[field] = field == 'body_units' ? 1 : 'changed',
      );
      await expectLater(read(kept.id), throwsFormatException);
      final page = await list();
      expect(page.drafts, isEmpty);
      expect(page.invalid, 1);
      expect(await (await retainedFile()).exists(), isTrue);
    });
  }
  test(
    'missing known schema key cannot masquerade as unknown baseline',
    () async {
      final kept = await ChapterDraftStore.retain(capture(draft));
      await mutate(
        (data) =>
            data
              ..remove('baseline_sha256')
              ..['extra'] = null,
      );
      await expectLater(read(kept.id), throwsFormatException);
    },
  );
  test('partial files are preserved, not recovered', () async {
    final kept = await ChapterDraftStore.retain(capture(draft));
    final file = await retainedFile();
    await file.writeAsString('{"body":');
    await expectLater(read(kept.id), throwsFormatException);
    expect((await list()).invalid, 1);
    expect(await file.readAsString(), '{"body":');
  });
  test(
    'rejects overlong or incomplete Unicode without creating copies',
    () async {
      for (final body in [
        'x' * (ChapterDraftStore.maxUnits + 1),
        '\ud800',
        '\udc00',
      ]) {
        await expectLater(
          ChapterDraftStore.retain(capture(body)),
          throwsFormatException,
        );
      }
      expect((await list()).drafts, isEmpty);
    },
  );
  test('refuses obstructed evidence paths', () async {
    await File('${root.path}/.shufang').writeAsString('obstruction');
    await expectLater(
      ChapterDraftStore.retain(capture(draft)),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File('${root.path}/.shufang').readAsString(), 'obstruction');
  });
  test('rejects traversal addresses and filenames', () async {
    await expectLater(
      ChapterDraftStore.list(
        root: root.path,
        book: '../outside',
        chapter: '第一章',
      ),
      throwsFormatException,
    );
    await expectLater(read('../outside'), throwsFormatException);
  });
  test('oversized or missing files are not presented as recoverable', () async {
    final kept = await ChapterDraftStore.retain(capture(draft));
    final file = await retainedFile();
    await file.writeAsBytes(List.filled(4 * 1024 * 1024 + 1, 32));
    await expectLater(read(kept.id), throwsFormatException);
    expect((await list()).invalid, 1);
    await file.rename('${file.path}.parked');
    await expectLater(read(kept.id), throwsFormatException);
  });
  test('listing bounds are explicit without dropping retained files', () async {
    for (var i = 0; i < 21; i++) {
      await ChapterDraftStore.retain(capture('合成副本 $i'));
    }
    final page = await list();
    expect(page.drafts.length, 20);
    expect(page.limited, isTrue);
    expect(
      (await root
              .list(recursive: true)
              .where((e) => e.path.endsWith('.json'))
              .toList())
          .length,
      21,
    );
  });

  testWidgets('notice retains frozen copy while later input stays unretained', (
    tester,
  ) async {
    queue.stage(address, draft);
    await queue.flush(address);
    final activeQueue = queue;
    final container = ProviderContainer(
      overrides: [chapterSaveQueueProvider.overrideWith((ref) => activeQueue)],
    );
    disposeQueue = () {
      container.dispose();
      activeQueue.dispose();
    };
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: ChapterSaveNotice(address: address)),
        ),
      ),
    );
    await withIo(tester, () async {
      await tester.tap(find.text('保留当前草稿到本机'));
      activeQueue.stage(address, '继续编辑');
    });
    await tester.pumpAndSettle();
    expect((await tester.runAsync(list))!.drafts.single.body, draft);
    expect(find.textContaining('当前修改尚未确认保留'), findsOneWidget);
    expect(activeQueue.draftFor(address), '继续编辑');
    expect(activeQueue.problemFor(address), ChapterSaveProblem.baselineMissing);
    await tester.pumpWidget(const SizedBox());
    disposeQueue();
    disposeQueue = () {};
  });
  testWidgets('failed retention keeps memory and does not claim success', (
    tester,
  ) async {
    queue.stage(address, draft);
    await queue.flush(address);
    await tester.runAsync(
      () => File('${root.path}/.shufang').writeAsString('blocked'),
    );
    final container = ProviderContainer(
      overrides: [chapterSaveQueueProvider.overrideWith((ref) => queue)],
    );
    disposeQueue = () {
      container.dispose();
      queue.dispose();
    };
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: ChapterSaveNotice(address: address)),
        ),
      ),
    );
    await withIo(tester, () => tester.tap(find.text('保留当前草稿到本机')));
    expect(find.textContaining('未能确认草稿已保留'), findsOneWidget);
    expect(find.textContaining('此版本已明确保留'), findsNothing);
    expect(queue.draftFor(address), draft);
    expect(queue.problemFor(address), ChapterSaveProblem.baselineMissing);
    await tester.pumpWidget(const SizedBox());
    disposeQueue();
    disposeQueue = () {};
  });
  testWidgets('late retention result cannot mark another pane as retained', (
    tester,
  ) async {
    queue.stage(address, draft);
    await queue.flush(address);
    final next = ChapterAddress(root.path, address.book, '第二章');
    queue.stage(next, '另一章草稿');
    await queue.flush(next);
    final container = ProviderContainer(
      overrides: [chapterSaveQueueProvider.overrideWith((ref) => queue)],
    );
    disposeQueue = () {
      container.dispose();
      queue.dispose();
    };
    Future<void> pump(ChapterAddress current) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: ChapterSaveNotice(address: current)),
        ),
      ),
    );
    await pump(address);
    await tester.runAsync(() async {
      await tester.tap(find.text('保留当前草稿到本机'));
      await pump(next);
      for (var i = 0; i < 500 && (await list()).drafts.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('此版本已明确保留'), findsNothing);
    expect(find.textContaining('已校验本机副本'), findsNothing);
    expect((await tester.runAsync(list))!.drafts.single.body, draft);
    expect(queue.draftFor(next), '另一章草稿');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    disposeQueue();
    disposeQueue = () {};
  });
  testWidgets(
    'readonly history rechecks before copy and clears on address switch',
    (tester) async {
      final kept = await tester.runAsync(
        () => ChapterDraftStore.retain(capture(draft)),
      );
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
      Future<void> pump(ChapterAddress current) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChapterDraftHistory(address: current)),
        ),
      );
      await withIo(tester, () => pump(address));
      final row = find.textContaining('${kept!.capturedAt.toLocal()}');
      await withIo(tester, () async {
        await tester.tap(row);
      });
      await tester.pumpAndSettle();
      expect(find.text(draft), findsOneWidget);
      await tester.ensureVisible(find.text('复制这份草稿'));
      await withIo(tester, () async {
        await tester.tap(find.text('复制这份草稿'));
      });
      await tester.pumpAndSettle();
      expect(copied, draft);
      await tester.runAsync(() async {
        await mutate((data) => data..['body'] = '损坏');
      });
      await withIo(tester, () async {
        await tester.tap(find.text('复制这份草稿'));
      });
      await tester.pumpAndSettle();
      expect(find.text(draft), findsNothing);
      expect(find.textContaining('未能核实或复制'), findsOneWidget);
      await withIo(
        tester,
        () => pump(ChapterAddress(root.path, address.book, '第二章')),
      );
      expect(find.text(draft), findsNothing);
      await tester.pumpAndSettle();
      expect(find.textContaining('没有可查看'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      disposeQueue();
      disposeQueue = () {};
    },
  );
}
