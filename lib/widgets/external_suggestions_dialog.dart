import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/external_suggestions.dart';
import '../store/editor_store.dart';

import '../services/chapter_save_queue.dart';
import '../services/revision_review.dart';

final suggestionOpen = StateProvider.autoDispose
    .family<bool, TextEditingController>((ref, c) => false);

void showExternalSuggestions(BuildContext context, WidgetRef ref) {
  final editor = ref.read(editorControllerProvider);
  if (editor != null) {
    final state = ref.read(suggestionOpen(editor.controller).notifier);
    state.state = !state.state;
  }
}

/// A transient mark, separate from both the user's selection and saved annotations.
class ReviewPane extends StatefulWidget {
  const ReviewPane({
    super.key,
    required this.open,
    required this.address,
    required this.source,
    required this.focus,
    required this.close,
    required this.apply,
    required this.child,
  });
  final bool open;
  final ChapterAddress address;
  final TextEditingController source;
  final FocusNode focus;
  final VoidCallback close;
  final bool Function(TextRange, String) apply;
  final Widget child;
  @override
  State<ReviewPane> createState() => _ReviewPaneState();
}

class _ReviewPaneState extends State<ReviewPane> {
  final area = GlobalKey();
  final strip = GlobalKey<_SuggestionStripState>();
  bool dragStart = false;
  Offset? dragOrigin;
  TextPosition? dragAnchor;
  void begin(DragDownDetails d) {
    final render = editor?.renderEditable;
    final span = mark;
    if (render == null || span == null) return;
    Offset point(int at, TextAffinity affinity) => render.localToGlobal(
      render
          .getLocalRectForCaret(TextPosition(offset: at, affinity: affinity))
          .center,
    );
    final a = point(span.start, TextAffinity.downstream);
    final b = point(span.end, TextAffinity.upstream);
    dragStart =
        (d.globalPosition - a).distance < (d.globalPosition - b).distance;
    dragOrigin = d.globalPosition;
    dragAnchor = TextPosition(
      offset: dragStart ? span.start : span.end,
      affinity: dragStart ? TextAffinity.downstream : TextAffinity.upstream,
    );
  }

  void drag(DragUpdateDetails d) {
    final span = mark;
    final render = editor?.renderEditable;
    if (span == null ||
        render == null ||
        dragOrigin == null ||
        dragAnchor == null ||
        snapshot != widget.source.text ||
        !widget.source.value.composing.isCollapsed) {
      return;
    }
    // Growing the comparison text can resize the manuscript during a drag.
    // Track the pointer relative to the original character, even after reflow.
    final origin = render.localToGlobal(
      render.getLocalRectForCaret(dragAnchor!).center,
    );
    final at =
        render
            .getPositionForPoint(origin + (d.globalPosition - dragOrigin!))
            .offset;
    final next = TextRange(
      start: dragStart ? at : span.start,
      end: dragStart ? span.end : at,
    );
    if (next.start >= next.end ||
        next.start < 0 ||
        next.end > widget.source.text.length ||
        next == span) {
      return;
    }
    if (strip.currentState?.adjust(next) == true) setState(() => mark = next);
  }

  TextRange? mark;
  String? snapshot;
  EditableTextState? get editor =>
      widget.focus.context?.findAncestorStateOfType<EditableTextState>();

  void reveal(TextRange? span) {
    if (!mounted || !widget.open) return;
    setState(() {
      mark = span;
      snapshot = widget.source.text;
    });
    final state = editor;
    if (span == null ||
        state == null ||
        !widget.source.value.composing.isCollapsed) {
      return;
    }
    final render = state.renderEditable;
    if (!render.attached || !render.hasSize) return;
    final start = render.getLocalRectForCaret(TextPosition(offset: span.start));
    final end = render.getLocalRectForCaret(TextPosition(offset: span.end));
    if (start.top >= 0 && end.bottom <= render.size.height) return;
    final offset = render.offset;
    if (offset is ScrollPosition && offset.hasContentDimensions) {
      final top =
          (offset.pixels + start.top - render.size.height * .25)
              .clamp(offset.minScrollExtent, offset.maxScrollExtent)
              .toDouble();
      if (MediaQuery.disableAnimationsOf(context)) {
        offset.jumpTo(top);
      } else {
        offset.animateTo(
          top,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    } else {
      state.bringIntoView(TextPosition(offset: span.start));
    }
  }

  @override
  void didUpdateWidget(ReviewPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.open || oldWidget.source != widget.source) {
      mark = null;
      snapshot = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final span = mark;
    final state = span == null ? null : editor;
    final marker =
        span == null || state == null
            ? null
            : _ProofMark(state, area, widget.source, snapshot!, span);
    return LayoutBuilder(
      builder:
          (context, bounds) => Column(
            children: [
              Expanded(
                child: Stack(
                  key: area,
                  fit: StackFit.expand,
                  children: [
                    widget.child,
                    if (marker != null)
                      MouseRegion(
                        hitTestBehavior: HitTestBehavior.deferToChild,
                        cursor: SystemMouseCursors.resizeLeftRight,
                        child: GestureDetector(
                          dragStartBehavior: DragStartBehavior.down,
                          onPanDown: begin,
                          onPanUpdate: drag,
                          child: CustomPaint(painter: marker),
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.open)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: bounds.maxHeight * .45,
                  ),
                  child: SuggestionStrip(
                    key: strip,
                    source: widget.source,
                    address: widget.address,
                    close: widget.close,
                    apply: widget.apply,
                    reveal: reveal,
                  ),
                ),
            ],
          ),
    );
  }
}

class _ProofMark extends CustomPainter {
  _ProofMark(this.editor, this.area, this.source, this.snapshot, this.span)
    : super(repaint: Listenable.merge([source, editor.renderEditable.offset]));
  final EditableTextState editor;
  final GlobalKey area;
  final TextEditingController source;
  final String snapshot;
  final TextRange span;
  final handles = <Offset>[];
  @override
  bool hitTest(Offset position) =>
      handles.any((h) => (position - h).distance <= 13);
  @override
  void paint(Canvas canvas, Size size) {
    handles.clear();
    if (!editor.mounted ||
        source.text != snapshot ||
        !source.value.composing.isCollapsed) {
      return;
    }
    final render = editor.renderEditable;
    final box = area.currentContext?.findRenderObject();
    if (box == null || !render.attached || !render.hasSize) return;
    final origin = render.localToGlobal(Offset.zero, ancestor: box);
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: span.start, extentOffset: span.end),
    );
    canvas.save();
    canvas.clipRect(origin & render.size);
    final wash = Paint()..color = const Color(0x38DB9227);
    final line =
        Paint()
          ..color = const Color(0xCEC88924)
          ..strokeWidth = 1.5;
    for (final b in boxes) {
      final rect = b.toRect().shift(origin);
      canvas.drawRect(rect, wash);
      canvas.drawLine(rect.bottomLeft, rect.bottomRight, line);
    }
    canvas.restore();
    final ink = Paint()..color = const Color(0xFFBF711F);
    final outline = Paint()..color = const Color(0xFFFFF5DF);
    for (final first in [true, false]) {
      final pos = TextPosition(
        offset: first ? span.start : span.end,
        affinity: first ? TextAffinity.downstream : TextAffinity.upstream,
      );
      final rect = render.getLocalRectForCaret(pos).shift(origin);
      if (rect.bottom < origin.dy ||
          rect.top > origin.dy + render.size.height) {
        continue;
      }
      final h = Offset(
        rect.center.dx.clamp(6.0, size.width < 12 ? 6.0 : size.width - 6),
        (first ? rect.top - 3 : rect.bottom + 3).clamp(
          6.0,
          size.height < 12 ? 6.0 : size.height - 6,
        ),
      );
      handles.add(h);
      canvas.drawRect(Rect.fromLTWH(rect.left, rect.top, 2, rect.height), ink);
      canvas.drawCircle(h, 6, outline);
      canvas.drawCircle(h, 4.7, ink);
    }
  }

  @override
  bool shouldRepaint(_ProofMark oldDelegate) => true;
}

class SuggestionStrip extends StatefulWidget {
  const SuggestionStrip({
    super.key,
    required this.address,
    required this.source,
    required this.close,
    required this.apply,
    this.reveal,
  });
  final ValueChanged<TextRange?>? reveal;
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
  final review = RevisionReview();
  int slot = 0;
  ({TextRange span, String original, String expected, int slot})? lastEdit;

  ChapterSaveReceipt? _receipt(ChapterSaveReceipt? before) {
    final current = chapterSaveQueue.receiptFor(widget.address);
    if (identical(before, current) ||
        chapterSaveQueue.draftFor(widget.address) != widget.source.text) {
      return null;
    }
    return current;
  }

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
      preview = null;
      matches.clear();
      _showMark();
      notice = '正文已变化，请重新选取原文';
    }
  }

  @override
  void dispose() {
    widget.source.removeListener(_invalidate);
    draft.dispose();
    super.dispose();
  }

  final matches = <int>[];
  int occurrence = 0;
  TextRange? preview;
  bool manual = false;
  bool adjust(TextRange next) {
    if (baseline != widget.source.text ||
        !widget.source.value.composing.isCollapsed ||
        help) {
      return false;
    }
    setState(() {
      range = next;
      manual = true;
      notice = '已调整范围';
    });
    return true;
  }

  void _showMark() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.reveal?.call(
          help || baseline != widget.source.text ? null : range ?? preview,
        );
      }
    });
  }

  void _pick(int i, ExternalSuggestion item) {
    occurrence = i;
    preview = TextRange(
      start: matches[i],
      end: matches[i] + item.before.length,
    );
    range = matches.length == 1 ? preview : null;
    manual = false;
    notice = matches.length == 1 ? '已定位' : '有多处相同原句';
    _showMark();
  }

  void _load(int i, ExternalSuggestion item) {
    index = i;
    draft.text = edits[i] ?? item.after;
    final text = baseline = widget.source.text;
    matches.clear();
    range = null;
    preview = null;
    manual = false;
    for (
      int at = text.indexOf(item.before);
      at >= 0;
      at = text.indexOf(item.before, at + 1)
    ) {
      matches.add(at);
    }
    if (matches.isNotEmpty) {
      _pick(0, item);
    } else {
      notice = '没找到这句，请在正文中选取';
      _showMark();
    }
  }

  void _accept(TextRange target, String replacement, ExternalSuggestion item) {
    final source = widget.source;
    if (range != target ||
        baseline != source.text ||
        !source.value.composing.isCollapsed ||
        !draft.value.composing.isCollapsed ||
        draft.text != replacement ||
        replacement.trim().isEmpty) {
      return;
    }
    final original = target.textInside(source.text);
    final before = chapterSaveQueue.receiptFor(widget.address);
    final ok = widget.apply(target, replacement);
    setState(() {
      if (ok) {
        review.applied(
          slot,
          _receipt(before),
          original: original,
          proposed: item.after,
          applied: replacement,
          resized: original != item.before,
        );
        lastEdit = (
          slot: slot,
          span: TextRange(
            start: target.start,
            end: target.start + replacement.length,
          ),
          original: original,
          expected: source.text,
        );
      }
      notice = ok ? '已替换' : '章节状态已变，请重新打开';
      range = null;
      preview = null;
      matches.clear();
      baseline = null;
      manual = false;
      _showMark();
    });
  }

  void _undo(ExternalSuggestion item) {
    final undo = lastEdit;
    if (undo == null ||
        widget.source.text != undo.expected ||
        !widget.source.value.composing.isCollapsed ||
        !draft.value.composing.isCollapsed) {
      return;
    }
    final before = chapterSaveQueue.receiptFor(widget.address);
    if (widget.apply(undo.span, undo.original)) {
      setState(() {
        review.undone(undo.slot, _receipt(before));
        lastEdit = null;
        _load(index, item);
      });
    }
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
          if (item != null) slot = items.indexOf(item);
          return ListenableBuilder(
            listenable: Listenable.merge([widget.source, draft]),
            builder: (context, _) {
              final source = widget.source.value;
              final target = range;
              final composing =
                  !source.composing.isCollapsed ||
                  !draft.value.composing.isCollapsed;
              final selected = source.selection;
              final ready =
                  !composing &&
                  selected.isValid &&
                  !selected.isCollapsed &&
                  selected.end <= source.text.length;
              final current = target?.textInside(source.text);
              final replacement = draft.text;
              final decision = review.decision(slot);
              final declined = decision == RevisionDecision.declined;
              final enabled =
                  target != null &&
                  !declined &&
                  !composing &&
                  replacement.trim().isNotEmpty &&
                  replacement != current;
              final theme = Theme.of(context);
              Widget icon(String tip, IconData glyph, VoidCallback? tap) =>
                  IconButton(
                    tooltip: tip,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(glyph, size: 19),
                    onPressed: tap,
                  );
              final actions = <Widget>[
                if (!help && item != null) ...[
                  icon(
                    '上一条',
                    Icons.chevron_left,
                    index == 0 || composing
                        ? null
                        : () =>
                            setState(() => _load(index - 1, items[index - 1])),
                  ),
                  Text(
                    '${index + 1} / ${items.length}',
                    style: theme.textTheme.labelMedium,
                  ),
                  icon(
                    '下一条',
                    Icons.chevron_right,
                    index + 1 >= items.length || composing
                        ? null
                        : () =>
                            setState(() => _load(index + 1, items[index + 1])),
                  ),
                  if (lastEdit != null)
                    icon(
                      '撤回本次替换',
                      Icons.undo_rounded,
                      composing ? null : () => _undo(item),
                    ),
                ],
                const Spacer(),
                if (!help && item != null)
                  FilledButton(
                    onPressed:
                        enabled
                            ? () => _accept(target, replacement, item)
                            : null,
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    child: Text(notice == '已替换' ? '已替换' : '替换原文'),
                  ),
                icon('助手技能与本章投递地址', Icons.link_rounded, () {
                  setState(() => help = !help);
                  _showMark();
                }),
                icon('回到正文', Icons.close_rounded, widget.close),
              ];
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, color: theme.dividerColor),
                  LayoutBuilder(
                    builder: (context, box) {
                      final tight =
                          box.maxWidth <
                          350 * MediaQuery.textScalerOf(context).scale(1);
                      if (tight) {
                        return FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children:
                                actions.where((w) => w is! Spacer).toList(),
                          ),
                        );
                      }
                      return Row(children: actions);
                    },
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      key: ValueKey((index, help)),
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (help) ...[
                            if (!review.isEmpty)
                              ListenableBuilder(
                                listenable: chapterSaveQueue,
                                builder:
                                    (context, _) => Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 10,
                                      ),
                                      child: Text(
                                        '本轮取舍 · 每条建议只计最后一次选择\n'
                                        '直接采用 ${review.count(RevisionDecision.direct)}　'
                                        '改后采用 ${review.count(RevisionDecision.edited)}　'
                                        '改了范围 ${review.count(RevisionDecision.resized)}　'
                                        '不用 ${review.count(RevisionDecision.declined)}　'
                                        '撤回 ${review.count(RevisionDecision.undone)}　'
                                        '保存未核实 ${review.count(RevisionDecision.unverified)}\n'
                                        '只统计本次操作，关闭建议栏后清空。不会记为写作偏好。',
                                      ),
                                    ),
                              ),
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
                                  await Clipboard.setData(
                                    ClipboardData(text: skill),
                                  );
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
                          ] else if (item == null) ...[
                            Text(
                              result.hasError
                                  ? '无法读取建议，请核对章节和文件格式。'
                                  : result.hasData
                                  ? '本章暂无建议。投递后重新打开即可查看。'
                                  : '正在读取建议…',
                            ),
                            TextButton(
                              onPressed: () => setState(() => help = true),
                              child: const Text('助手技能与本章投递地址'),
                            ),
                          ] else ...[
                            ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 36),
                              child: Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 6,
                                children: [
                                  if (matches.length > 1 && !manual) ...[
                                    icon(
                                      '上一处',
                                      Icons.arrow_back_rounded,
                                      composing
                                          ? null
                                          : () => setState(
                                            () => _pick(
                                              (occurrence - 1) % matches.length,
                                              item,
                                            ),
                                          ),
                                    ),
                                    Text(
                                      '第 ${occurrence + 1} / ${matches.length} 处',
                                    ),
                                    icon(
                                      '下一处',
                                      Icons.arrow_forward_rounded,
                                      composing
                                          ? null
                                          : () => setState(
                                            () => _pick(
                                              (occurrence + 1) % matches.length,
                                              item,
                                            ),
                                          ),
                                    ),
                                    TextButton(
                                      onPressed:
                                          composing
                                              ? null
                                              : () => adjust(preview!),
                                      child: const Text('选这处'),
                                    ),
                                  ] else if (target != null) ...[
                                    InkWell(
                                      onTap: _showMark,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.my_location,
                                            size: 15,
                                            color: Color(0xffbf711f),
                                          ),
                                          const SizedBox(width: 5),
                                          Flexible(
                                            child: Text(
                                              manual
                                                  ? '已调整范围'
                                                  : '已定位原句 · 拖动两端调整',
                                              style:
                                                  theme.textTheme.labelMedium,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (manual && matches.isNotEmpty)
                                      TextButton(
                                        onPressed:
                                            composing
                                                ? null
                                                : () => setState(
                                                  () => _pick(occurrence, item),
                                                ),
                                        child: const Text('恢复原范围'),
                                      ),
                                  ] else if (notice != '已替换')
                                    Text(
                                      notice ?? '',
                                      style: theme.textTheme.labelMedium,
                                    ),
                                  if (ready)
                                    TextButton(
                                      onPressed: () {
                                        if (widget.source.value != source) {
                                          return;
                                        }
                                        baseline = source.text;
                                        adjust(
                                          TextRange(
                                            start: selected.start,
                                            end: selected.end,
                                          ),
                                        );
                                        _showMark();
                                      },
                                      child: const Text('用正文选区'),
                                    ),
                                  if (declined ||
                                      (target != null && decision == null))
                                    TextButton(
                                      onPressed:
                                          composing
                                              ? null
                                              : () => setState(
                                                () =>
                                                    review.toggleDecline(slot),
                                              ),
                                      child: Text(declined ? '重新考虑' : '这次不用'),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 4),
                            LayoutBuilder(
                              builder: (context, box) {
                                final original = Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0x18DB9227),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  constraints: const BoxConstraints(
                                    maxHeight: 112,
                                  ),
                                  child: SingleChildScrollView(
                                    child: Text(
                                      current ?? item.before,
                                      style: theme.textTheme.bodyMedium,
                                    ),
                                  ),
                                );
                                final edit = TextField(
                                  controller: draft,
                                  minLines: 1,
                                  maxLines: 4,
                                  style: theme.textTheme.bodyMedium,
                                  onChanged: (v) => edits[index] = v,
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 10,
                                    ),
                                    hintText: '输入改文',
                                    border: OutlineInputBorder(),
                                  ),
                                );
                                if (box.maxWidth < 480) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      original,
                                      const SizedBox(height: 5),
                                      edit,
                                    ],
                                  );
                                }
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: original),
                                    const Padding(
                                      padding: EdgeInsets.all(8),
                                      child: Icon(
                                        Icons.arrow_forward_rounded,
                                        size: 18,
                                      ),
                                    ),
                                    Expanded(child: edit),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 5),
                            Text(item.reason, style: theme.textTheme.bodySmall),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
