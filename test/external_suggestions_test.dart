import 'package:flutter/material.dart';
import 'package:shufang_flutter/widgets/external_suggestions_dialog.dart';
import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/services/external_suggestions.dart';

void main() {
  testWidgets(
    'long chapter shows the target and dragging adjusts only the proposal',
    (tester) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('proof-'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final address = ChapterAddress(dir!.path, '合成', '一');
      await tester.runAsync(() async {
        final file = File(suggestionsPath(address));
        await file.parent.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'version': 1,
            'book': '合成',
            'chapter': '一',
            'items': [
              {'before': '蓝色', 'after': '灰色', 'reason': '色调更暗。' * 75},
            ],
          }),
        );
      });
      final prefix = '门关上了。\n' * 95;
      final text = '$prefix她的蓝色围巾。';
      final source = TextEditingController(text: text);
      final focus = FocusNode();
      addTearDown(source.dispose);
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReviewPane(
              open: true,
              address: address,
              source: source,
              focus: focus,
              close: () {},
              apply: (span, change) {
                source.text = source.text.replaceRange(
                  span.start,
                  span.end,
                  change,
                );
                return true;
              },
              child: TextField(
                controller: source,
                focusNode: focus,
                expands: true,
                maxLines: null,
                style: const TextStyle(fontSize: 24),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 60 && find.text('替换原文').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      final render =
          tester
              .state<EditableTextState>(find.byType(EditableText).first)
              .renderEditable;
      expect(render.offset.pixels, greaterThan(0));
      expect(find.text('替换原文').hitTestable(), findsOneWidget);
      final caret = render.getLocalRectForCaret(
        TextPosition(offset: prefix.length + 4),
      );
      final at = render.localToGlobal(
        Offset(caret.center.dx, caret.bottom + 3),
      );
      final gesture = await tester.startGesture(at);
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      final end = render.getLocalRectForCaret(
        TextPosition(offset: prefix.length + 6),
      );
      await gesture.moveTo(at + Offset(end.center.dx - caret.center.dx, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('蓝色围巾'), findsOneWidget);
      expect(source.text, text);
      await tester.tap(find.text('恢复原范围'));
      await tester.pumpAndSettle();
      expect(find.text('蓝色'), findsOneWidget);
      expect(source.text, text);
      await tester.tap(find.text('替换原文'));
      await tester.pumpAndSettle();
      expect(source.text, '$prefix她的灰色围巾。');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'ambiguous anchors need a fresh selection and edits invalidate undo',
    (tester) async {
      final root = await tester.runAsync(
        () => Directory.systemTemp.createTemp('strip'),
      );
      final address = ChapterAddress(root!.path, '书', '章');
      final file = File(suggestionsPath(address));
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'version': 1,
            'book': '书',
            'chapter': '章',
            'items': [
              {'before': '雨', 'after': '雪', 'reason': '合成测试'},
              {'before': '风', 'after': '雾', 'reason': '另一个位置'},
            ],
          }),
        );
      });
      addTearDown(() => root.delete(recursive: true));
      final source = TextEditingController(text: '雨又雨');
      addTearDown(source.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SuggestionStrip(
              address: address,
              source: source,
              close: () {},
              apply: (span, text) {
                source.text = source.text.replaceRange(
                  span.start,
                  span.end,
                  text,
                );
                return true;
              },
            ),
          ),
        ),
      );
      for (var i = 0; i < 60 && find.text('替换原文').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      bool enabled() =>
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed !=
          null;
      expect(enabled(), isFalse);
      await tester.tap(find.byTooltip('下一条'));
      await tester.pump();
      expect(enabled(), isFalse);
      await tester.tap(find.byTooltip('上一条'));
      await tester.pump();
      await tester.tap(find.byTooltip('下一处'));
      await tester.pump();
      expect(find.text('第 2 / 2 处'), findsOneWidget);
      expect(enabled(), isFalse);
      await tester.tap(find.text('选这处'));
      await tester.pump();
      expect(enabled(), isTrue);
      await tester.tap(find.text('这次不用'));
      await tester.pump();
      expect(enabled(), isFalse);
      await tester.tap(find.byTooltip('下一条'));
      await tester.pump();
      await tester.tap(find.byTooltip('上一条'));
      await tester.pump();
      expect(find.text('重新考虑'), findsOneWidget);
      await tester.tap(find.text('重新考虑'));
      await tester.pump();
      await tester.tap(find.text('选这处'));
      await tester.pump();
      expect(source.text, '雨又雨');
      await tester.tap(find.text('恢复原范围'));
      await tester.pump();
      expect(enabled(), isFalse);
      source.selection = const TextSelection(baseOffset: 3, extentOffset: 2);
      await tester.pump();
      await tester.tap(find.text('用正文选区'));
      await tester.pump();
      expect(enabled(), isTrue);
      source.value = source.value.copyWith(
        composing: const TextRange(start: 2, end: 3),
      );
      await tester.pump();
      expect(enabled(), isFalse);
      source.clearComposing();
      await tester.pump();
      await tester.tap(find.text('替换原文'));
      await tester.pump();
      expect(source.text, '雨又雪');
      expect(find.byTooltip('撤回本次替换'), findsOneWidget);
      source.text = '雨又雪。';
      source.text = '雨又雪';
      await tester.pump();
      expect(find.byTooltip('撤回本次替换'), findsNothing);
      expect(enabled(), isFalse);
    },
  );
  test(
    'external suggestions stay local, bounded and chapter specific',
    () async {
      final dir = await Directory.systemTemp.createTemp('proposal');
      addTearDown(() => dir.delete(recursive: true));
      final a = ChapterAddress(dir.path, '书', '章');
      final other = ChapterAddress(dir.path, '书', '另一章');
      expect(await readSuggestions(a), isEmpty);
      final f = File(suggestionsPath(a));
      await f.parent.create(recursive: true);
      final data = {
        'version': 1,
        'book': '书',
        'chapter': '章',
        'items': [
          {'before': '雨停', 'after': '雨歇', 'reason': '节奏'},
        ],
      };
      final raw = jsonEncode(data);
      await f.writeAsString(raw);
      expect((await readSuggestions(a)).single.after, '雨歇');
      expect(await readSuggestions(other), isEmpty);
      expect(() => parseSuggestions(raw, other), throwsFormatException);
      expect(
        () => parseSuggestions(raw.replaceFirst('雨停', ''), a),
        throwsFormatException,
      );
      expect(anchorStatus('雨停了', '雨停'), '原句唯一匹配');
      expect(anchorStatus('哈哈哈', '哈哈'), contains('重复'));
      expect(anchorStatus('下雨', '雨停'), contains('未找到'));
      await f.writeAsString(' ' * 1048577);
      await expectLater(readSuggestions(a), throwsFormatException);
    },
  );
}
