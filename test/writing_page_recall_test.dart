import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/writing_context.dart';

void main() {
  final chapter =
      '开场合成线索，墨契封在灰盒里。${'合成段落。' * 2000}'
      '中段合成线索，墨契移到了第三层。${'虚构章末记录。' * 2800}章末标记';

  WritingContextPlan plan({
    String request = '「墨契」的去向和章末有什么关系？',
    String? manuscript,
    int budget = 4000,
    WritingTask task = WritingTask.discussion,
    int? selectionStart,
    int? selectionEnd,
    List<Map<String, String>> history = const [],
  }) => WritingContextBuilder.build(
    request: request,
    manuscript: manuscript ?? chapter,
    budget: budget,
    task: task,
    selectionStart: selectionStart,
    selectionEnd: selectionEnd,
    history: history,
    book: '合成作品',
    chapter: '合成章节',
    sourceId: 'synthetic-source',
  );

  Map<String, dynamic> source(WritingContextPlan result) {
    final content = result.messages[1]['content']!;
    return jsonDecode(content.substring(content.indexOf('\n') + 1))
        as Map<String, dynamic>;
  }

  List<Map<String, dynamic>> excerpts(WritingContextPlan result) =>
      (source(result)['excerpts'] as List).cast<Map<String, dynamic>>();

  for (final budget in [4000, 8000, 16000]) {
    test('anchored recall exposes the nearest earlier evidence at $budget', () {
      final tailOnly = plan(request: '（墨契）的去向和章末有什么关系？', budget: budget);
      final recalled = plan(budget: budget);
      expect(excerpts(tailOnly).single['text'], isNot(contains('墨契')));

      final [earlier, tail] = excerpts(recalled);
      expect(earlier['text'], contains('墨契移到了第三层'));
      expect(earlier['text'], isNot(contains('墨契封在灰盒里')));
      expect(earlier['text'].length, lessThanOrEqualTo(320));
      expect(earlier['end'] as int, lessThanOrEqualTo(tail['start'] as int));
      expect(tail['text'], endsWith('章末标记'));
      expect(
        tail['text'].length,
        greaterThanOrEqualTo(tailOnly.sourceUnits * 2 ~/ 3),
      );
      for (final span in [earlier, tail]) {
        expect(
          span['text'],
          chapter.substring(span['start'] as int, span['end'] as int),
        );
      }
      expect(
        source(recalled)['selection_strategy'],
        'quoted_term_and_chapter_end',
      );
      expect(recalled.description, contains('含当前章前文命中片段及章末'));
      expect(recalled.toPacket()['version'], 1);
      expect(recalled.usedUnits, lessThanOrEqualTo(budget));
    });
  }

  test(
    'does not expand a complete chapter, a tail hit, or a missing anchor',
    () {
      final cases = [
        plan(manuscript: '这一章只有一条墨契记录。'),
        plan(request: '请讨论“章末标记”'),
        plan(request: '查找『另一章的线索』'),
        plan(request: '讨论墨契在哪里'),
      ];
      for (final result in cases) {
        expect(result.recalledEarlierExcerpt, isFalse);
        expect(excerpts(result), hasLength(1));
        expect(source(result).containsKey('selection_strategy'), isFalse);
      }
    },
  );

  test(
    'editor selection and other writing tasks keep their existing scopes',
    () {
      final start = chapter.indexOf('章末标记');
      final selected = plan(selectionStart: start, selectionEnd: start + 4);
      expect(source(selected)['focus'], {'start': start, 'end': start + 4});
      expect(excerpts(selected).single['text'], endsWith('章末标记'));
      expect(selected.recalledEarlierExcerpt, isFalse);

      for (final task in WritingTask.values.where(
        (t) => t != WritingTask.discussion,
      )) {
        final result = plan(task: task);
        expect(
          excerpts(result),
          hasLength(task == WritingTask.summary ? 2 : 1),
        );
        expect(result.recalledEarlierExcerpt, isFalse);
      }
    },
  );

  test(
    'JSON escaping and supplementary characters preserve budget and history',
    () {
      final units = '𠮷"🙂\\\n' * 3000;
      final manuscript = '$units 墨契取出 $units 尾部🙂';
      final history = [
        {'role': 'user', 'content': '前轮问题'},
        {'role': 'assistant', 'content': '前轮完整回答'},
        {'role': 'user', 'content': '未完成的问题'},
      ];
      final result = plan(
        manuscript: manuscript,
        history: history,
        request: '谈谈"墨契"',
      );
      expect(result.recalledEarlierExcerpt, isTrue);
      expect(result.usedUnits, lessThanOrEqualTo(4000));
      expect(result.historyTurns, 1);
      expect(result.messages.sublist(2, 4), equals(history.take(2).toList()));
      for (final span in excerpts(result)) {
        final value = span['text'] as String;
        expect(
          value,
          manuscript.substring(span['start'] as int, span['end'] as int),
        );
        expect(utf8.decode(utf8.encode(value)), value);
      }
    },
  );

  test(
    'an oversized latest turn gives unused history budget to original prose',
    () {
      const request = '请讨论章末发生了什么。';
      final withoutHistory = plan(request: request);
      final blockedHistory = plan(
        request: request,
        history: [
          {'role': 'user', 'content': '较早的短问题'},
          {'role': 'assistant', 'content': '较早的短回答'},
          {'role': 'user', 'content': '上一轮问题'},
          {'role': 'assistant', 'content': '合成回答' * 900},
        ],
      );
      expect(blockedHistory.messages, withoutHistory.messages);
      expect(blockedHistory.historyTurns, 0);
      expect(blockedHistory.omittedTurns, 2);
      expect(blockedHistory.description, contains('较早的 2 轮未发送'));
      expect(blockedHistory.usedUnits, lessThanOrEqualTo(4000));
    },
  );

  test(
    'unused history space keeps the latest complete turn and more chapter evidence',
    () {
      const fact = '本轮签收单写明：林觉是发令者。';
      final chapter = '${'·' * 30000}章末标记。';
      final factStart = chapter.length - 3000;
      final manuscript = chapter.replaceRange(
        factStart,
        factStart + fact.length,
        fact,
      );
      const latest = [
        {'role': 'user', 'content': '门是否已锁？'},
        {'role': 'assistant', 'content': '草案中门锁过。'},
      ];
      final result = plan(
        manuscript: manuscript,
        request: '章末值守记录谁负责发令？',
        history: [
          {'role': 'user', 'content': '旧复述。' * 250},
          {'role': 'assistant', 'content': '旧回答。' * 20},
          ...latest,
        ],
      );
      expect(result.historyTurns, 1);
      expect(result.omittedTurns, 1);
      expect(result.messages.sublist(2, 4), latest);
      expect(result.excerpts.single.text, contains(fact));
      expect(result.excerpts.single.end, chapter.length);
      expect(result.usedUnits, lessThanOrEqualTo(4000));
    },
  );

  test('an answer code name does not displace recent evidence', () {
    const fact = '本轮签收单写明：林觉是发令者。';
    final base = '墨契封在旧灰盒。${'·' * 30000}';
    final position = base.length - 3350;
    final chapter = base.replaceRange(position, position + fact.length, fact);
    for (final request in [
      '请用「墨契」作回答示例的代号。章末谁下令？',
      '请用「墨契」作为本次回答中的代号。章末谁下令？',
    ]) {
      final answerLabel = plan(manuscript: chapter, request: request);
      expect(answerLabel.recalledEarlierExcerpt, isFalse, reason: request);
      expect(answerLabel.excerpts.single.text, contains(fact), reason: request);
    }
    final evidence = plan(manuscript: chapter, request: '回查前文：「墨契」在哪里？');
    expect(evidence.recalledEarlierExcerpt, isTrue);
    expect(evidence.excerpts.first.text, contains('墨契封在旧灰盒。'));
  });

  test(
    'chapter expansion keeps the first hit when a second term also occurs',
    () {
      const earlier = '银盒收在库房。';
      const firstHit = '墨契是口令。';
      const lateFact = '本轮签收单写明：林觉是发令者。';
      final chapter = ('·' * 30000)
          .replaceRange(100, 100 + earlier.length, earlier)
          .replaceRange(26750, 26750 + firstHit.length, firstHit)
          .replaceRange(27400, 27400 + lateFact.length, lateFact);
      final context = plan(
        manuscript: chapter,
        request: '请梳理「墨契」和「银盒」与章末下令的关系',
        history: const [
          {'role': 'user', 'content': '门是否已锁？'},
          {'role': 'assistant', 'content': '草案中门锁过。'},
        ],
      );
      final evidence = context.excerpts.map((excerpt) => excerpt.text).join();
      expect(evidence, contains(firstHit));
      expect(evidence, contains(lateFact));
      expect(evidence, isNot(contains(earlier)));
      expect(context.historyTurns, 1);
      expect(context.usedUnits, lessThanOrEqualTo(4000));
    },
  );

  test(
    'a shorter chapter still keeps recent history that fits the actual remainder',
    () {
      final result = plan(
        manuscript: '合成章末有一盏灯。',
        history: [
          {'role': 'user', 'content': '上一轮问题'},
          {'role': 'assistant', 'content': '合成回答' * 400},
        ],
      );
      expect(result.sourceUnits, '合成章末有一盏灯。'.length);
      expect(result.historyTurns, 1);
      expect(result.omittedTurns, 0);
    },
  );

  test(
    'falls back to the chapter end when the serialized excerpt is too costly',
    () {
      final manuscript =
          '${'合成段落。' * 20}${'\\' * 200}墨契${'\\' * 200}${'虚构章末。' * 2000}';
      final history = [
        {'role': 'user', 'content': '上一轮问题'},
        {'role': 'assistant', 'content': '上一轮回答'},
      ];
      final result = plan(
        manuscript: manuscript,
        request: '${'字' * 2875}“墨契”',
        history: history,
      );
      final baseline = plan(
        manuscript: manuscript,
        request: '${'字' * 2875}（墨契）',
        history: history,
      );
      expect(baseline.sourceUnits, greaterThanOrEqualTo(256));
      expect(baseline.sourceUnits, lessThan(650));
      expect(result.recalledEarlierExcerpt, isFalse);
      expect(excerpts(result), excerpts(baseline));
    },
  );
}
