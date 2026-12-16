import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

// Keep the import local to the planner being compared in each checkout.
// ignore: avoid_relative_lib_imports
import '../lib/services/writing_context.dart';

typedef Span = ({int start, int end});

class ContextCase {
  final String id;
  final String chapter;
  final String question;
  final String anchor;
  final Map<String, List<String>> facts;
  final List<String> recentFacts;
  final Map<String, ({String mention, String qualified})> conflicts;
  final bool expectNoExpansion;
  final String? selection;
  final List<Map<String, String>> history;

  const ContextCase({
    required this.id,
    required this.chapter,
    required this.question,
    required this.anchor,
    this.facts = const {},
    this.recentFacts = const [],
    this.conflicts = const {},
    this.expectNoExpansion = false,
    this.selection,
    this.history = const [],
  });

  Span mark(String evidence) {
    final start = chapter.indexOf(evidence);
    if (start < 0 || chapter.indexOf(evidence, start + 1) >= 0) {
      throw FormatException('Evidence must label exactly one span in $id');
    }
    return (start: start, end: start + evidence.length);
  }
}

List<ContextCase> developmentCases() {
  final gap = '无关过场。' * 4000;
  const register = '值守簿正式记载：墨契实际存放在蓝匣，白匣为空。';
  const copy = '抄错的一行写着墨契在白匣；这张错误表单没有给出正确地点。';
  const tail = '巡夜人念了一遍「墨契」，只问该开哪个匣。';
  const question = '「墨契」实际存放在哪个匣？';
  final repeatedAtEnd = '$register$gap$tail';
  return [
    ContextCase(
      id: 'unique-early',
      chapter: '雾灯盒落在木桌下。$gap门口积了水。',
      question: '「雾灯盒」在哪儿，章末提到了什么？',
      anchor: '雾灯盒',
      facts: const {
        'box_location': ['雾灯盒落在木桌下。'],
        'at_the_door': ['门口积了水。'],
      },
      recentFacts: const ['at_the_door'],
    ),
    ContextCase(
      id: 'nearer-mention-is-incorrect',
      chapter: '$register$gap$copy$gap天亮后巡夜人问该开哪个匣。',
      question: question,
      anchor: '墨契',
      facts: const {
        'actual_location': [register],
      },
      conflicts: const {'copying_error': (mention: '墨契在白匣', qualified: copy)},
    ),
    ContextCase(
      id: 'tail-repeats-anchor',
      chapter: repeatedAtEnd,
      question: question,
      anchor: '墨契',
      facts: const {
        'actual_location': [register],
      },
    ),
    ContextCase(
      id: 'explicit-earlier-with-tail-repeat',
      chapter: repeatedAtEnd,
      question: '回查前文：$question 对照章末巡夜人在问什么。',
      anchor: '墨契',
      facts: const {
        'actual_location': [register],
        'question_at_end': [tail],
      },
      recentFacts: const ['question_at_end'],
    ),
    ContextCase(
      id: 'two-independent-earlier-facts',
      chapter: '松针盒第一次落款是顾真。$gap松针盒第二次落款是秦诺。$gap雨停了。',
      question: '「松针盒」两次分别由谁落款？',
      anchor: '松针盒',
      facts: const {
        'first_signature': ['松针盒第一次落款是顾真。'],
        'second_signature': ['松针盒第二次落款是秦诺。'],
      },
    ),
    ContextCase(
      id: 'tail-is-sufficient',
      chapter: '朱签只是临时摆在窗台。$gap门房将朱签收进左边抽屉。',
      question: '「朱签」现在在哪？',
      anchor: '朱签',
      facts: const {
        'current_location': ['门房将朱签收进左边抽屉。'],
      },
      recentFacts: const ['current_location'],
      expectNoExpansion: true,
    ),
    ContextCase(
      id: 'missing-in-manuscript',
      chapter: '墙上有一排钟。$gap值夜人收了雨衣。',
      question: '回查前文：「白铜铃」藏在哪里？',
      anchor: '白铜铃',
      expectNoExpansion: true,
      history: const [
        {'role': 'user', 'content': '候选情节里有一枚白铜铃。'},
        {'role': 'assistant', 'content': '候选可让白铜铃藏在墙里。'},
      ],
    ),
    ContextCase(
      id: 'selection-priority',
      chapter: '$repeatedAtEnd$gap门外无声。',
      question: '回查前文：选区里，巡夜人关于「墨契」在问什么？',
      anchor: '墨契',
      facts: const {
        'watchmans_question': [tail],
      },
      expectNoExpansion: true,
      selection: tail,
    ),
  ];
}

List<ContextCase> coldAuditCases() {
  const recentSpeaker = '本段值守记录：说“关窗”的是邱岑。';
  final speakerChapter =
      '冰廊录：墙上有一只铜铃，早已不响。${'·' * 30000}'
      '铜铃仍挂在门旁。他只说了一遍“关窗”，全楼便熄了灯。章末标记。';
  final speakerStart = speakerChapter.length - 3350;
  final gap = '无关过场。' * 4000;
  const ordinaryRule = '传令簿：通常红筹码代表允许点灯。';
  const exception = '更次簿：今夜发出的是黑潮禁灯令，任何信号都不改变它。';
  return [
    ContextCase(
      id: 'cold-recall-displaces-speaker',
      chapter: speakerChapter.replaceRange(
        speakerStart,
        speakerStart + recentSpeaker.length,
        recentSpeaker,
      ),
      question: '回查前文：关于「铜铃」这一幕，章末谁下令关窗？',
      anchor: '铜铃',
      facts: const {
        'closing_order_speaker': [recentSpeaker],
      },
      recentFacts: const ['closing_order_speaker'],
      expectNoExpansion: true,
    ),
    ContextCase(
      id: 'cold-rule-needs-exception',
      chapter: '$ordinaryRule$gap$exception$gap更鼓响，灯匠举起红筹码，等守夜人复核。章末标记。',
      question: '回查前文：「红筹码」是否表示允许点灯？请同时说明旧规与今夜的特例。',
      anchor: '红筹码',
      facts: const {
        'ordinary_rule': [ordinaryRule],
        'tonight_exception': [exception],
      },
    ),
  ];
}

Map<String, Object?> evaluate(ContextCase example, int budget) {
  final selection =
      example.selection == null ? null : example.mark(example.selection!);
  final manuscript = example.chapter;
  final plan = WritingContextBuilder.build(
    request: example.question,
    manuscript: manuscript,
    task: WritingTask.discussion,
    budget: budget,
    book: '合成作品',
    chapter: '合成章节',
    sourceId: 'synthetic/${example.id}',
    selectionStart: selection?.start,
    selectionEnd: selection?.end,
    history: example.history,
  );
  final messages = plan.toPacket()['messages'] as List<Map<String, String>>;
  final messageUnits = messages.fold(0, (sum, m) => sum + m['content']!.length);
  if (messageUnits > budget || messages.last['content'] != example.question) {
    throw const FormatException('Request or UTF-16 budget changed');
  }
  final message = messages[1];
  final content = message['content']!;
  final source =
      jsonDecode(content.substring(content.indexOf('\n') + 1))
          as Map<String, dynamic>;
  if (message['role'] != 'user' ||
      source['kind'] != 'manuscript_snapshot' ||
      source['source_id'] != 'synthetic/${example.id}' ||
      source['book'] != '合成作品' ||
      source['chapter'] != '合成章节' ||
      source['total_units'] != manuscript.length) {
    throw const FormatException('Unexpected manuscript snapshot');
  }
  final spans = <Span>[];
  var anchorDelivered = false;
  for (final row in source['excerpts'] as List) {
    final start = row['start'] as int;
    final end = row['end'] as int;
    final text = row['text'] as String;
    if (start < (spans.isEmpty ? 0 : spans.last.end) ||
        start >= end ||
        end > manuscript.length ||
        manuscript.substring(start, end) != text ||
        utf8.decode(utf8.encode(text)) != text) {
      throw const FormatException('Excerpt is not a complete source range');
    }
    spans.add((start: start, end: end));
    anchorDelivered |= text.contains(example.anchor);
  }
  bool delivered(Span gold) =>
      spans.any((span) => span.start <= gold.start && span.end >= gold.end);

  if (spans.isEmpty ||
      (selection == null && spans.last.end != manuscript.length) ||
      (selection != null &&
          (!delivered(selection) ||
              source['focus']?['start'] != selection.start ||
              source['focus']?['end'] != selection.end ||
              spans.length != 1))) {
    throw const FormatException('Required chapter end or selection is missing');
  }
  final facts = {
    for (final entry in example.facts.entries)
      entry.key: entry.value.map(example.mark).toList().any(delivered),
  };
  final covered = facts.values.where((value) => value).length;
  return {
    'case': example.id,
    'budget_units': budget,
    'message_units': messageUnits,
    'anchor_delivered': anchorDelivered,
    'facts': facts,
    'coverage':
        facts.isEmpty
            ? 'not_applicable'
            : covered == facts.length
            ? 'complete'
            : covered == 0
            ? 'missing'
            : 'partial',
    'recent_facts': {
      for (final name in example.recentFacts) name: facts[name]!,
    },
    'conflicts': {
      for (final entry in example.conflicts.entries)
        entry.key: {
          'mention_delivered': delivered(example.mark(entry.value.mention)),
          'qualification_delivered': delivered(
            example.mark(entry.value.qualified),
          ),
        },
    },
    'added_earlier_excerpt': spans.length > 1,
    'unwanted_expansion': example.expectNoExpansion && spans.length > 1,
    'source_ranges': spans.map((span) => [span.start, span.end]).toList(),
  };
}

void main() {
  const report = bool.fromEnvironment('SHUFANG_CONTEXT_REPORT');
  for (final example in [...developmentCases(), ...coldAuditCases()]) {
    for (final budget in [4000, 8000, 16000]) {
      test('${example.id} / $budget', () {
        final row = evaluate(example, budget);
        if (report) {
          // Prefix separates per-case JSON from the Flutter runner's output.
          // ignore: avoid_print
          print('CONTEXT_EVAL ${jsonEncode(row)}');
        } else {
          expect(row['unwanted_expansion'], isFalse);
          final recent = row['recent_facts'] as Map<String, bool>;
          expect(recent.values, everyElement(isTrue));
        }
      });
    }
  }
}
