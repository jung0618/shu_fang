import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/external_suggestions.dart';
import '../store/editor_store.dart';

import '../services/chapter_save_queue.dart';

final suggestionOpen = StateProvider.autoDispose
    .family<bool, TextEditingController>((ref, c) => false);

void showExternalSuggestions(BuildContext context, WidgetRef ref) {
  final editor = ref.read(editorControllerProvider);
  if (editor != null) {
    final state = ref.read(suggestionOpen(editor.controller).notifier);
    state.state = !state.state;
  }
}

class SuggestionStrip extends StatefulWidget {
  const SuggestionStrip({
    super.key,
    required this.address,
    required this.source,
    required this.close,
    required this.apply,
  });
  final ChapterAddress address;
  final TextEditingController source;
  final VoidCallback close;
  final bool Function(TextRange, String) apply;
  @override
  State<SuggestionStrip> createState() => _SuggestionStripState();
}

class _SuggestionStripState extends State<SuggestionStrip> {
  late final pending = readSuggestions(widget.address);
  final draft = TextEditingController();
  final edits = <int, String>{};
  int index = 0;
  bool help = false;
  String? baseline;
  TextRange? range;
  String? notice;
  ({TextRange span, String original, String expected})? lastEdit;
  @override
  void initState() {
    super.initState();
    widget.source.addListener(_invalidate);
  }

  void _invalidate() {
    if (lastEdit != null && lastEdit!.expected != widget.source.text) {
      lastEdit = null;
      if (range == null) notice = '正文已变化，请重新选取原文';
    }
    if (baseline != null && widget.source.text != baseline) {
      baseline = null;
      range = null;
      notice = '正文已变化，请重新选取原文';
    }
  }

  @override
  void dispose() {
    widget.source.removeListener(_invalidate);
    draft.dispose();
    super.dispose();
  }

  void _load(int i, ExternalSuggestion item) {
    index = i;
    draft.text = edits[i] ?? item.after;
    final text = baseline = widget.source.text;
    final pos = text.indexOf(item.before);
    range =
        pos >= 0 && text.indexOf(item.before, pos + 1) < 0
            ? TextRange(start: pos, end: pos + item.before.length)
            : null;
    notice = anchorStatus(text, item.before);
  }

  bool initialized = false;
  @override
  Widget build(BuildContext context) {
    final address = widget.address;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: FutureBuilder<List<ExternalSuggestion>>(
        future: pending,
        builder: (context, result) {
          final items = result.data ?? [];
          if (!initialized && items.isNotEmpty) {
            _load(0, items.first);
            initialized = true;
          }
          final item = items.isEmpty ? null : items[index];
          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (item != null) ...[
                      IconButton(
                        tooltip: '上一条',
                        onPressed:
                            index == 0
                                ? null
                                : () => setState(
                                  () => _load(index - 1, items[index - 1]),
                                ),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Text('${index + 1} / ${items.length}'),
                      IconButton(
                        tooltip: '下一条',
                        onPressed:
                            index + 1 >= items.length
                                ? null
                                : () => setState(
                                  () => _load(index + 1, items[index + 1]),
                                ),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                    TextButton(
                      onPressed: () => setState(() => help = !help),
                      child: const Text('助手技能与本章投递地址'),
                    ),
                    TextButton(
                      onPressed: widget.close,
                      child: const Text('回到正文'),
                    ),
                  ],
                ),
                if (help) ...[
                  const Text('复制内容仅含通用说明。请单独告知助手要处理的章节。'),
                  TextButton.icon(
                    icon: const Icon(Icons.copy_rounded),
                    label: const Text('复制书坊技能'),
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      var message = '已复制，可粘贴给助手或保存为 SKILL.md';
                      try {
                        final skill = await rootBundle.loadString(
                          '.agents/skills/shufang-suggestions/SKILL.md',
                        );
                        await Clipboard.setData(ClipboardData(text: skill));
                      } catch (_) {
                        message = '复制失败，请检查剪贴板后重试。';
                      }
                      if (context.mounted) {
                        messenger.showSnackBar(
                          SnackBar(content: Text(message)),
                        );
                      }
                    },
                  ),

                  SelectableText(suggestionsPath(address)),
                ] else if (item == null)
                  Text(
                    result.hasError
                        ? '无法读取建议，请核对章节和文件格式。'
                        : result.hasData
                        ? '本章暂无建议。投递后重新打开即可查看。'
                        : '正在读取建议…',
                  )
                else
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: widget.source,
                    builder: (context, value, _) {
                      final selected = value.selection;
                      final target = range;
                      final undo = lastEdit;
                      final ready =
                          value.composing.isCollapsed &&
                          selected.isValid &&
                          !selected.isCollapsed &&
                          selected.end <= value.text.length;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('原句　${item.before}'),
                          Text(
                            '理由　${item.reason}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(notice ?? ''),
                              if (undo != null)
                                TextButton(
                                  onPressed:
                                      !value.composing.isCollapsed
                                          ? null
                                          : () {
                                            if (lastEdit != undo ||
                                                widget.source.text !=
                                                    undo.expected ||
                                                !widget
                                                    .source
                                                    .value
                                                    .composing
                                                    .isCollapsed) {
                                              return;
                                            }
                                            if (widget.apply(
                                              undo.span,
                                              undo.original,
                                            )) {
                                              setState(() {
                                                lastEdit = null;
                                                _load(index, item);
                                              });
                                            }
                                          },
                                  child: const Text('撤回本次替换'),
                                ),
                              TextButton(
                                onPressed:
                                    ready
                                        ? () => setState(() {
                                          baseline = value.text;
                                          range = TextRange(
                                            start: selected.start,
                                            end: selected.end,
                                          );
                                          notice = '已重新选定';
                                        })
                                        : null,
                                child: const Text('用正文选区'),
                              ),
                            ],
                          ),
                          if (target != null)
                            Text('将替换　${target.textInside(value.text)}'),
                          TextField(
                            controller: draft,
                            minLines: 1,
                            maxLines: 4,
                            onChanged: (v) => edits[index] = v,
                            decoration: const InputDecoration(
                              labelText: '改文',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: ValueListenableBuilder<TextEditingValue>(
                              valueListenable: draft,
                              builder:
                                  (context, edit, _) => FilledButton(
                                    onPressed:
                                        target == null ||
                                                !value.composing.isCollapsed ||
                                                !edit.composing.isCollapsed ||
                                                edit.text.trim().isEmpty ||
                                                edit.text ==
                                                    target.textInside(
                                                      value.text,
                                                    )
                                            ? null
                                            : () {
                                              if (range != target ||
                                                  baseline !=
                                                      widget.source.text ||
                                                  !widget
                                                      .source
                                                      .value
                                                      .composing
                                                      .isCollapsed ||
                                                  !draft
                                                      .value
                                                      .composing
                                                      .isCollapsed ||
                                                  draft.text != edit.text) {
                                                return;
                                              }
                                              final ok = widget.apply(
                                                target,
                                                edit.text,
                                              );
                                              setState(() {
                                                if (ok) {
                                                  lastEdit = (
                                                    span: TextRange(
                                                      start: target.start,
                                                      end:
                                                          target.start +
                                                          edit.text.length,
                                                    ),
                                                    original: target.textInside(
                                                      value.text,
                                                    ),
                                                    expected:
                                                        widget.source.text,
                                                  );
                                                }
                                                notice =
                                                    ok ? '已替换' : '章节状态已变，请重新打开';
                                                range = null;
                                                baseline = null;
                                              });
                                            },
                                    child: const Text('替换原文'),
                                  ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
