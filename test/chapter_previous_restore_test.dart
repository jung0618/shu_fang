import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/pages/editor_page.dart';
import 'package:shufang_flutter/services/chapter_draft_store.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/store/editor_store.dart';
import 'package:shufang_flutter/store/local_data_source.dart';
import 'package:shufang_flutter/theme/app_theme.dart';
import 'package:shufang_flutter/widgets/chapter_recovery_dialog.dart';

void main() {
  const book = '合成作品';
  const chapter = '第一章';
  const current = '这是当前稿。🌙\n另起一行。';
  const previous = '这是上一版。😀';
  late Directory root;
  late ChapterAddress address;
  late File disk;
  late File recovery;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('shufang-previous-restore-');
    address = ChapterAddress(root.path, book, chapter);
    disk = File('${root.path}/books/$book/chapters/$chapter.md');
    recovery = File('${disk.parent.path}/.recovery/$chapter.md.previous');
    await recovery.parent.create(recursive: true);
    await disk.writeAsString(current);
    await recovery.writeAsString(previous);
    localDataSource.selectWorkspace(root.path, isPrimary: false);
    await chapterSaveQueue.load(address);
  });

  tearDown(() async {
    await chapterSaveQueue.flushAll();
    chapterSaveQueue.releaseSavedDrafts();
    await root.delete(recursive: true); // One dedicated synthetic directory.
  });

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 200; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        if (ready()) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('The synthetic editor did not reach the expected state');
    });
  }

  Future<TextEditingController> openPreview(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentBookProvider.overrideWith((ref) => book),
          currentChapterProvider.overrideWith((ref) => chapter),
          openBuffersProvider.overrideWith(
            (ref) => [ChapterBuffer(bookId: book, chapterId: chapter)],
          ),
          activeBufferIndexProvider.overrideWith((ref) => 0),
          showAiPanelProvider.overrideWith((ref) => false),
        ],
        child: MaterialApp(theme: AppTheme.light, home: const EditorPage()),
      ),
    );
    final editor = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '开始你的故事...',
      skipOffstage: false,
    );
    await waitFor(tester, () => editor.evaluate().isNotEmpty);
    final controller = tester.widget<TextField>(editor).controller!;
    await tester.pump();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.tap(find.text('查看／恢复上一版'));
    await waitFor(
      tester,
      () => find.textContaining('上一版记录时间').evaluate().isNotEmpty,
    );
    expect(find.byType(ChapterRecoveryDialog), findsOneWidget);
    return controller;
  }

  Future<void> closeEditor(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await chapterSaveQueue.flushAll();
      await tester.pump();
    });
    expect(tester.takeException(), isNull);
  }

  Future<void> clickRestore(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, '恢复上一版'));
    await tester.pump();
  }

  testWidgets(
    'toolbar restores through the real editor after keeping current text',
    (tester) async {
      final controller = await openPreview(tester);
      expect(controller.text, current);
      expect(chapterSaveQueue.draftFor(address), current);
      await clickRestore(tester);
      await waitFor(tester, () => controller.text == previous);
      expect(chapterSaveQueue.draftFor(address), previous);
      await tester.runAsync(() async {
        expect(await disk.readAsString(), current);
        final copies = await ChapterDraftStore.list(
          root: root.path,
          book: book,
          chapter: chapter,
        );
        expect(copies.drafts.single.body, current);
        expect(copies.drafts.single.automaticSlot, isNull);
        expect(await chapterSaveQueue.flush(address), isTrue);
        expect(await disk.readAsString(), previous);
        expect(await chapterSaveQueue.flushAutomaticDraft(address), isTrue);
      });
      await closeEditor(tester);
    },
  );

  testWidgets('text changed and reverted keeps an open preview invalid', (
    tester,
  ) async {
    final controller = await openPreview(tester);
    controller.text = '刚编辑的文字';
    controller.text = current;
    await clickRestore(tester);
    expect(find.textContaining('编辑器已变化'), findsOneWidget);
    expect(controller.text, current);
    expect(chapterSaveQueue.draftFor(address), current);
    await closeEditor(tester);
  });

  testWidgets(
    'a composing change invalidates the preview even with identical text',
    (tester) async {
      final controller = await openPreview(tester);
      controller.value = controller.value.copyWith(
        composing: const TextRange(start: 0, end: 1),
      );
      controller.clearComposing();
      await clickRestore(tester);
      expect(find.textContaining('结束输入法组字'), findsOneWidget);
      expect(controller.text, current);
      await closeEditor(tester);
    },
  );

  testWidgets(
    'same-mtime external file replacement leaves both versions alone',
    (tester) async {
      final controller = await openPreview(tester);
      await tester.runAsync(() async {
        final mtime = await disk.lastModified();
        await disk.writeAsString('外部磁盘文字。');
        await disk.setLastModified(mtime);
      });
      await clickRestore(tester);
      await waitFor(
        tester,
        () => find.textContaining('磁盘正文已变化').evaluate().isNotEmpty,
      );
      expect(controller.text, current);
      expect(chapterSaveQueue.draftFor(address), current);
      await tester.runAsync(
        () async => expect(await disk.readAsString(), '外部磁盘文字。'),
      );
      await closeEditor(tester);
    },
  );

  testWidgets('the preview cannot restore a changed previous file', (
    tester,
  ) async {
    final controller = await openPreview(tester);
    await tester.runAsync(() => recovery.writeAsString('另一份上一版。'));
    await clickRestore(tester);
    await waitFor(
      tester,
      () => find.textContaining('上一版已变化').evaluate().isNotEmpty,
    );
    expect(controller.text, current);
    expect(chapterSaveQueue.draftFor(address), current);
    await closeEditor(tester);
  });

  testWidgets(
    'backup write failure keeps the current text and disk unchanged',
    (tester) async {
      final controller = await openPreview(tester);
      await tester.runAsync(
        () => File('${root.path}/.shufang').writeAsString('合成阻挡文件'),
      );
      await clickRestore(tester);
      await waitFor(
        tester,
        () => find.textContaining('无法校验上一版').evaluate().isNotEmpty,
      );
      expect(controller.text, current);
      expect(chapterSaveQueue.draftFor(address), current);
      await tester.runAsync(
        () async => expect(await disk.readAsString(), current),
      );
      await closeEditor(tester);
    },
  );

  testWidgets('identical text leaves the restore action unavailable', (
    tester,
  ) async {
    await tester.runAsync(() => recovery.writeAsString(current));
    await openPreview(tester);
    expect(find.text('上一版与当前正文相同。'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '恢复上一版'))
          .onPressed,
      isNull,
    );
    await closeEditor(tester);
  });
}
