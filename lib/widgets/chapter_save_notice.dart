import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/chapter_save_queue.dart';
import '../services/chapter_draft_store.dart';
import '../store/editor_store.dart'
    show chapterSaveChangesProvider, chapterSaveQueueProvider;
import 'chapter_draft_history.dart';

/// Shown for the actual pane's address, including split editors.
class ChapterSaveNotice extends ConsumerStatefulWidget {
  final ChapterAddress address;
  const ChapterSaveNotice({super.key, required this.address});

  @override
  ConsumerState<ChapterSaveNotice> createState() => _ChapterSaveNoticeState();
}

class _ChapterSaveNoticeState extends ConsumerState<ChapterSaveNotice> {
  bool _retaining = false;
  bool _history = false;
  int? _retainedRevision;
  String? _retentionMessage;
  int _generation = 0;

  @override
  void didUpdateWidget(covariant ChapterSaveNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.address != widget.address) {
      _generation++;
      _retaining = false;
      _history = false;
      _retainedRevision = null;
      _retentionMessage = null;
    }
  }

  Future<void> _retain() async {
    final queue = ref.read(chapterSaveQueueProvider);
    final capture = queue.captureDraft(widget.address);
    if (capture == null || _retaining) return;
    final generation = ++_generation;
    setState(() {
      _retaining = true;
      _retentionMessage = null;
    });
    try {
      await ChapterDraftStore.retain(capture);
      if (!mounted || generation != _generation) return;
      setState(() {
        _retaining = false;
        _retainedRevision = capture.revision;
        _retentionMessage = null;
        _history = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _retaining = false;
        _retentionMessage = '未能确认草稿已保留，请先复制正文另行保存。正文须不超过 512,000 字符单位且字符完整。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final address = widget.address;
    final queue = ref.watch(chapterSaveChangesProvider);
    final problem = queue.problemFor(address);
    final capture = queue.captureDraft(address);
    final automatic = queue.automaticStatusFor(address);
    final message = switch (problem) {
      ChapterSaveProblem.diskChanged => '磁盘正文已变化，已阻止覆盖。请先复制当前正文，再核对外部版本。',
      ChapterSaveProblem.baselineMissing =>
        '缺少加载时的磁盘版本，已阻止保存。请先复制当前正文，再核对磁盘版本。',
      ChapterSaveProblem.unavailable => '未能确认保存完成，请检查文件与磁盘后手动重试。当前正文尚未确认保存。',
      null => '',
    };
    final colors = Theme.of(context).colorScheme;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (automatic != AutomaticDraftStatus.none)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              switch (automatic) {
                AutomaticDraftStatus.retained => '当前文字已保留本机自动副本；章节保存状态另行核对。',
                AutomaticDraftStatus.failed => '本机自动副本未能确认，请手动保留或复制当前文字。',
                AutomaticDraftStatus.writing => '正在保留本机自动副本…',
                _ => '当前修改等待保留本机自动副本…',
              },
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color:
                    automatic == AutomaticDraftStatus.failed
                        ? colors.error
                        : null,
              ),
            ),
          ),
        if (problem != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: colors.errorContainer,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message, style: TextStyle(color: colors.onErrorContainer)),
                const SizedBox(height: 6),
                Text(
                  automatic == AutomaticDraftStatus.retained
                      ? '当前文字已有本机自动副本；正文保存问题仍需核对。'
                      : _retainedRevision == capture?.revision &&
                          _retainedRevision != null
                      ? '此版本已明确保留到本机，可在“查看本机草稿”中找回；正文保存问题仍需核对。'
                      : _retainedRevision != null
                      ? '先前版本已保留，当前修改尚未确认保留到本机，请再次保留或复制。'
                      : '当前修改尚未确认保留到本机，退出前请保留草稿或另行复制。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
                if (_retentionMessage != null) Text(_retentionMessage!),
                Wrap(
                  children: [
                    TextButton.icon(
                      onPressed: _retaining ? null : _retain,
                      icon: const Icon(Icons.save_outlined, size: 16),
                      label: Text(_retaining ? '正在保留…' : '保留当前草稿到本机'),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.copy_outlined, size: 16),
                      label: const Text('复制当前正文'),
                      onPressed: () async {
                        final text = queue.draftFor(address);
                        if (text == null) return;
                        String feedback;
                        try {
                          await Clipboard.setData(ClipboardData(text: text));
                          feedback = '已复制当前正文；保存问题仍需核对。';
                        } catch (_) {
                          feedback = '复制未完成，请在编辑区选取正文后手动复制。';
                        }
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(SnackBar(content: Text(feedback)));
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => setState(() => _history = !_history),
            icon: const Icon(Icons.history_outlined, size: 16),
            label: Text(_history ? '收起本机草稿' : '查看本机草稿'),
          ),
        ),
        if (_history)
          ChapterDraftHistory(
            key: ValueKey(address),
            address: address,
            queue: queue,
          ),
      ],
    );
    if (!_history) return content;
    final height = MediaQuery.sizeOf(context).height;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: (height > 0 ? height : 600) * 0.5),
      child: SingleChildScrollView(child: content),
    );
  }
}
