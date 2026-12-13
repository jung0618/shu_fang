import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/services/external_suggestions.dart';

void main() {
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
