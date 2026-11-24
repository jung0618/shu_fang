import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/chapter_draft_store.dart';
import '../services/chapter_recovery.dart';
import '../services/chapter_save_queue.dart';
import '../services/editor_request_lease.dart';
import '../store/editor_store.dart';
import '../store/local_data_source.dart';

class ChapterRecoveryDialog extends ConsumerStatefulWidget {
  const ChapterRecoveryDialog({super.key});

  @override
  ConsumerState<ChapterRecoveryDialog> createState() =>
      _ChapterRecoveryDialogState();
}

class _ChapterRecoveryDialogState extends ConsumerState<ChapterRecoveryDialog> {
  late final EditorRequestLease _lease;
  late final Future<ChapterPreviousVersion?> _previous;
  late final ChapterAddress _address;
  late final TextEditingController? _controller;
  late final TextEditingValue? _currentValue;
  late final ChapterDraftCapture? _capture;
  bool _previewChanged = false;
  bool _restoring = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _lease = EditorRequestLease(ref);
    _address = ChapterAddress(
      localDataSource.storageRoot,
      _lease.book ?? '',
      _lease.chapter ?? '',
    );
    final editor = ref.read(editorControllerProvider);
    _controller = editor?.address == _address ? editor?.controller : null;
    _currentValue = _controller?.value;
    _capture = chapterSaveQueue.captureDraft(_address);
    _controller?.addListener(_editorChanged);
    ref.listenManual(editorControllerProvider, (_, next) {
      if (!identical(next?.controller, _controller) ||
          next?.address != _address) {
        _previewChanged = true;
      }
    });
    ref.listenManual(currentBookProvider, (_, __) => _previewChanged = true);
    ref.listenManual(currentChapterProvider, (_, __) => _previewChanged = true);
    _previous = ChapterRecovery.readPrevious(_address);
  }

  void _editorChanged() {
    final value = _controller?.value;
    if (value?.text != _currentValue?.text ||
        value?.composing != _currentValue?.composing) {
      _previewChanged = true;
    }
  }

  bool get _canRestore {
    if (!mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        !_lease.isCurrent ||
        _previewChanged) {
      return false;
    }
    final capture = _capture;
    final editor = ref.read(editorControllerProvider);
    final value = _controller?.value;
    final now = chapterSaveQueue.captureDraft(_address);
    return capture != null &&
        capture.baselineSha256 != null &&
        editor?.address == _address &&
        identical(editor?.controller, _controller) &&
        value != null &&
        value.composing.isCollapsed &&
        value.text == _currentValue?.text &&
        value.text == capture.body &&
        now?.revision == capture.revision &&
        now?.body == capture.body &&
        now?.baselineSha256 == capture.baselineSha256 &&
        !chapterSaveQueue.isWriting(_address) &&
        chapterSaveQueue.problemFor(_address) == null;
  }

  bool _checkPreview() {
    if (_canRestore) return true;
    _showError('当前正文、加载版本或编辑器已变化。请结束输入法组字，处理保存问题后重新打开核对。');
    return false;
  }

  void _showError(String message) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      _restoring = false;
      _error = message;
    });
  }

  Future<void> _restore(ChapterPreviousVersion previous) async {
    if (_restoring || !_checkPreview()) return;
    final capture = _capture!;
    setState(() {
      _restoring = true;
      _error = null;
    });
    try {
      if (await ChapterRecovery.readDiskSha256(_address) !=
          capture.baselineSha256) {
        _showError('磁盘正文已变化或无法核对。请保留当前草稿并核对磁盘版本。');
        return;
      }
      if (!_checkPreview()) return;
      await ChapterDraftStore.retain(capture);
      if (!_checkPreview()) return;
      final latest = await ChapterRecovery.readPrevious(_address);
      if (latest?.capturedAt != previous.capturedAt ||
          latest?.text != previous.text) {
        _showError('上一版已变化或无法核对。请重新打开查看。');
        return;
      }
      if (!_checkPreview()) return;
      if (await ChapterRecovery.readDiskSha256(_address) !=
          capture.baselineSha256) {
        _showError('磁盘正文已变化或无法核对。请核对磁盘版本后再试。');
        return;
      }
      if (!_checkPreview()) return;
      var applied = false;
      final request = ref.read(pendingChapterRestoreProvider.notifier);
      request.state = (
        address: _address,
        controller: _controller!,
        text: previous.text,
        onApplied: () => applied = true,
      );
      request.state = null;
      if (!applied) {
        _showError('当前编辑器已切换。请重新打开核对。');
        return;
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      _showError('无法校验上一版、磁盘正文或当前草稿副本。请先复制正文另行保存。');
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_editorChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ChapterPreviousVersion?>(
      future: _previous,
      builder: (context, snapshot) {
        final previous = snapshot.data;
        final sameText =
            previous != null && previous.text == _currentValue?.text;
        return AlertDialog(
          title: Text('查看上一版 · ${_lease.chapter}'),
          content: SizedBox(
            width: 800,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('恢复前会核对版本并在本机保留当前稿。确认后，上一版将进入编辑区，按正常流程保存，当前标记会清空。'),
                const SizedBox(height: 12),
                if (snapshot.connectionState != ConnectionState.done)
                  const Center(child: CircularProgressIndicator())
                else if (snapshot.hasError)
                  const Text('无法读取上一版，请检查本机文件。')
                else if (previous == null)
                  const Text('暂无上一版。章节再次保存后，这里会保留保存前的正文。')
                else ...[
                  Text(
                    '上一版记录时间：${previous.capturedAt.toLocal().toString().split('.').first}',
                  ),
                  if (sameText) const Text('上一版与当前正文相同。'),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: MediaQuery.sizeOf(context).height * 0.44,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final current = _Preview(
                          title: '当前正文',
                          text: _currentValue?.text ?? '',
                        );
                        final earlier = _Preview(
                          title: '上一版正文',
                          text: previous.text,
                        );
                        return constraints.maxWidth < 600
                            ? Column(
                              children: [
                                Expanded(child: current),
                                const SizedBox(height: 8),
                                Expanded(child: earlier),
                              ],
                            )
                            : Row(
                              children: [
                                Expanded(child: current),
                                const SizedBox(width: 12),
                                Expanded(child: earlier),
                              ],
                            );
                      },
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _restoring ? null : () => Navigator.of(context).pop(),
              child: const Text('保留当前稿'),
            ),
            FilledButton(
              onPressed:
                  previous == null || _restoring || sameText
                      ? null
                      : () => _restore(previous),
              child: Text(_restoring ? '正在核对并保留当前稿…' : '恢复上一版'),
            ),
          ],
        );
      },
    );
  }
}

class _Preview extends StatelessWidget {
  final String title;
  final String text;
  const _Preview({required this.title, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Expanded(
            child: SingleChildScrollView(
              child: SelectableText(text.isEmpty ? '（空白正文）' : text),
            ),
          ),
        ],
      ),
    );
  }
}
