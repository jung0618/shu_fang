import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/external_suggestions.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('bundled skill example passes the production reader', () async {
    final skill = await rootBundle.loadString(
      '.agents/skills/shufang-suggestions/SKILL.md',
    );
    final sample = skill.split('```json').last.split('```').first;
    final data = jsonDecode(sample);
    final a = ChapterAddress('local', data['book'], data['chapter']);
    final item = parseSuggestions(sample, a).single;
    expect(anchorStatus('雨停了。', item.before), '原句唯一匹配');
    expect(
      suggestionsPath(a),
      endsWith(
        '0d5bf511a8d96da2e2d2da3c8ad7bb524a55f2c1b456b37f2c03e10cf9e4ff4e.json',
      ),
    );
  });
}
