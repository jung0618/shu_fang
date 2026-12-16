import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/chapter_draft_store.dart';
import '../services/chapter_save_queue.dart';
import 'chapter_draft_comparison_panel.dart';

/// Keyed by the pane's address; reopening never inserts a copy into the editor.
class ChapterDraftHistory extends StatefulWidget {
  final ChapterAddress address;
  final ChapterSaveQueue? queue;
  const ChapterDraftHistory({super.key, required this.address, this.queue});

  @override
  State<ChapterDraftHistory> createState() => _ChapterDraftHistoryState();
}

class _ChapterDraftHistoryState extends State<ChapterDraftHistory> {
  ChapterDraftPage? _page;
  RetainedChapterDraft? _selected;
  String? _error;
  bool _busy = true;
  int _generation = 0;
  bool _comparing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ChapterDraftHistory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.address != widget.address) _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final address = widget.address;
    setState(() {
      _busy = true;
      _page = null;
      _selected = null;
      _error = null;
      _comparing = false;
    });
    try {
      final page = await ChapterDraftStore.list(
        root: address.root,
        book: address.book,
        chapter: address.chapter,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _page = page;
        _busy = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _busy = false;
        _error = '无法读取本机草稿，原文件已保留。';
      });
    }
  }

  Future<void> _open(RetainedChapterDraft entry, {bool copy = false}) async {
    final generation = ++_generation;
    final address = widget.address;
    setState(() {
      _busy = true;
      _selected = null;
      _error = null;
      _comparing = false;
    });
    try {
      // Reread before both viewing and copying; stale list rows are not proof.
      final draft = await ChapterDraftStore.read(
        root: address.root,
        book: address.book,
        chapter: address.chapter,
        id: entry.id,
        automaticSlot: entry.automaticSlot,
      );
      if (draft.bodySha256 != entry.bodySha256 ||
          draft.baselineSha256 != entry.baselineSha256) {
        throw const FormatException('草稿已变化');
      }
      if (!mounted || generation != _generation) return;
      if (copy) {
        await Clipboard.setData(ClipboardData(text: draft.body));
        if (!mounted || generation != _generation) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已复制保留的草稿；原稿与保存状态未改变。')));
      }
      setState(() {
        _selected = draft;
        _busy = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _busy = false;
        _error = copy ? '未能核实或复制草稿，请重新打开核对。' : '草稿缺失或校验失败，原文件已保留。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final address = widget.address;
    final page = _page;
    final selected = _selected;
    String preview(String body) {
      if (body.length <= 4000) return body;
      var end = 4000;
      final unit = body.codeUnitAt(end - 1);
      if (unit >= 0xd800 && unit <= 0xdbff) end--;
      return body.substring(0, end);
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 360),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${address.book} · ${address.chapter}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const Text('只读查看保留的副本。复制后请自行核对原稿；不会解除保存冲突。'),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (page != null && selected == null) ...[
              if (page.limited) const Text('仅扫描部分文件并展示至多 20 份，不保证包含全部最新草稿。'),
              if (page.invalid > 0)
                Text('本次有 ${page.invalid} 份文件未通过校验，未作为可恢复正文展示。'),
              if (page.drafts.isEmpty)
                const Text('没有可查看的本机草稿。仅显示已通过校验的手动或自动副本。'),
              for (final entry in page.drafts)
                TextButton(
                  onPressed: _busy ? null : () => _open(entry),
                  child: Text(
                    '${entry.capturedAt.toLocal()} · ${entry.automaticSlot == null ? '手动' : '自动'} · ${entry.body.length} 字符单位',
                  ),
                ),
            ],
            if (selected != null) ...[
              Text('保留时间：${selected.capturedAt.toLocal()}'),
              Text(
                selected.automaticSlot == null
                    ? '手动保留的副本，不参与自动轮换。'
                    : '自动副本，每章至多 5 份，较旧的自动副本会轮换。',
              ),
              Text(
                selected.baselineSha256 == null
                    ? '原磁盘版本未知。'
                    : '已保留加载时的版本指纹；未核对当前磁盘。',
              ),
              if (selected.body.length > 4000)
                const Text('正文较长，仅预览开头部分；复制会保留完整正文。'),
              SelectableText(
                selected.body.isEmpty ? '（保留的正文为空）' : preview(selected.body),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _open(selected, copy: true),
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('复制这份草稿'),
              ),
              if (widget.queue != null) ...[
                TextButton.icon(
                  onPressed:
                      _busy
                          ? null
                          : () => setState(() => _comparing = !_comparing),
                  icon: const Icon(Icons.compare_arrows_outlined, size: 16),
                  label: Text(_comparing ? '收起差异预览' : '与当前正文比较'),
                ),
                if (_comparing)
                  ChapterDraftComparisonPanel(
                    address: address,
                    queue: widget.queue!,
                    entry: selected,
                  ),
              ],
            ],
            TextButton(
              onPressed:
                  _busy
                      ? null
                      : selected == null
                      ? _load
                      : () => setState(() {
                        _selected = null;
                        _comparing = false;
                      }),
              child: Text(selected == null ? '重新读取' : '返回草稿列表'),
            ),
          ],
        ),
      ),
    );
  }
}
