import 'package:flutter/material.dart';

import '../services/chapter_draft_comparison.dart';
import '../services/chapter_draft_store.dart';
import '../services/chapter_save_queue.dart';

/// Created only by an explicit click in the actual pane's local draft history.
class ChapterDraftComparisonPanel extends StatefulWidget {
  final ChapterAddress address;
  final ChapterSaveQueue queue;
  final RetainedChapterDraft entry;
  const ChapterDraftComparisonPanel({
    super.key,
    required this.address,
    required this.queue,
    required this.entry,
  });

  @override
  State<ChapterDraftComparisonPanel> createState() =>
      _ChapterDraftComparisonPanelState();
}

class _ChapterDraftComparisonPanelState
    extends State<ChapterDraftComparisonPanel> {
  late ChapterDraftComparison _comparison;

  void _start() {
    _comparison = ChapterDraftComparison(
      queue: widget.queue,
      address: widget.address,
      entry: widget.entry,
    )..load();
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant ChapterDraftComparisonPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.address != widget.address ||
        oldWidget.queue != widget.queue ||
        oldWidget.entry != widget.entry) {
      _comparison.dispose();
      _start();
    }
  }

  @override
  void dispose() {
    _comparison.dispose();
    super.dispose();
  }

  static String _excerpt(String text) {
    if (text.isEmpty) return '（空）';
    if (text.length <= 4000) return text;
    var end = 4000;
    if (text.codeUnitAt(end - 1) >= 0xd800 &&
        text.codeUnitAt(end - 1) <= 0xdbff) {
      end--;
    }
    return '${text.substring(0, end)}\n…（仅显示此变化段的开头，完整草稿可另行复制）';
  }

  String _relation(String label, String? baseline) {
    if (baseline == null) return '$label：加载时的磁盘版本未知。';
    final disk = _comparison.diskSha256;
    if (disk == null) return '$label：本次无法核对磁盘版本。';
    return '$label：加载版本与本次磁盘${baseline == disk ? '一致' : '不同'}。';
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _comparison,
    builder: (context, _) {
      final diff = _comparison.difference;
      return Card(
        margin: const EdgeInsets.symmetric(vertical: 8),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('草稿差异预览', style: Theme.of(context).textTheme.titleSmall),
              const Text('比较打开时的当前正文与所选副本。当前正文和保存状态保持原样。'),
              if (_comparison.loading) const LinearProgressIndicator(),
              if (_comparison.stale)
                const Text('正文、加载版本或工作区已变化，旧比较已失效。请收起后重新比较。'),
              if (_comparison.error != null) Text(_comparison.error!),
              if (diff != null) ...[
                Text('磁盘核对时间：${_comparison.checkedAt!.toLocal()}'),
                Text(_relation('当前正文', _comparison.current!.baselineSha256)),
                Text(_relation('所选副本', _comparison.selected!.baselineSha256)),
                const Text('这是本次读取的版本观察；外部改动需重新核对。'),
                if (diff.removed.isEmpty && diff.added.isEmpty)
                  const Text('两份正文相同。')
                else ...[
                  const Divider(),
                  const Text('当前正文中的变化段'),
                  SelectableText(_excerpt(diff.removed)),
                  const Divider(),
                  const Text('所选草稿中的变化段'),
                  SelectableText(_excerpt(diff.added)),
                  Text(
                    '共同开头 ${diff.prefix.length}、结尾 ${diff.suffix.length} 字符单位未展开；多处修改合并为一个变化段。',
                  ),
                ],
              ],
            ],
          ),
        ),
      );
    },
  );
}
