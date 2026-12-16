import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../api/api_client.dart';
import '../api/api_routes.dart';
import '../services/editor_request_lease.dart';
import '../store/editor_store.dart';
import '../store/local_data_source.dart';
import '../theme/motion.dart';
import '../widgets/user_center.dart';

final inspireClientProvider = Provider<ApiClient>((ref) => apiClient);

/// 灵感生成页面
class InspirePage extends ConsumerStatefulWidget {
  const InspirePage({super.key});

  @override
  ConsumerState<InspirePage> createState() => _InspirePageState();
}

class _InspirePageState extends ConsumerState<InspirePage> {
  final TextEditingController _promptController = TextEditingController();
  String _result = '';
  String _reasoning = ''; // T-7: V4 推理内容 (CoT, 与 _result 互斥显示)
  bool _generating = false;
  bool _useLore = false;
  bool _complete = false;
  String? _problem;
  EditorRequestLease? _source;
  int _historyRevision = 0;
  bool _historyUnavailable = false;
  List<Map<String, dynamic>> _history = [];

  @override
  void initState() {
    super.initState();
    if (ref.read(engineReadyProvider)) _loadHistory();
  }

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final revision = ++_historyRevision;
    final lease = EditorRequestLease(ref);
    final client = ref.read(inspireClientProvider);
    final binding = client.capabilities;
    bool current() =>
        lease.isCurrent &&
        revision == _historyRevision &&
        identical(binding, client.capabilities);
    try {
      final res = await client.get(ApiRoutes.inspireHistory);
      if (!current()) return;
      if (!res.ok || res.data?['history'] is! List) {
        throw StateError('无可用记录');
      }
      final list =
          (res.data!['history'] as List).cast<Map<String, dynamic>>().toList();
      setState(() {
        _history = list;
        _historyUnavailable = false;
      });
    } catch (_) {
      if (current()) setState(() => _historyUnavailable = true);
    }
  }

  Future<void> _generate() async {
    final lease = EditorRequestLease(ref);
    final prompt = _promptController.text.trim();
    if (prompt.isEmpty || _generating || !ref.read(engineReadyProvider)) return;
    final model = ref.read(selectedModelProvider);
    final client = ref.read(inspireClientProvider);
    final binding = client.capabilities;
    final useLore = _useLore && lease.book != null && lease.chapter != null;
    final strategy = ref.read(aiContextStrategyProvider);
    if (binding == null || model.trim().isEmpty) return;
    void check() {
      if (!lease.isCurrent ||
          !identical(lease, _source) ||
          !identical(binding, client.capabilities) ||
          model != ref.read(selectedModelProvider) ||
          !ref.read(engineReadyProvider) ||
          (useLore && strategy != ref.read(aiContextStrategyProvider))) {
        throw StateError('写作位置或连接已变更');
      }
    }

    setState(() {
      _generating = true;
      _source = lease;
      _complete = false;
      _problem = null;
      _result = '';
      _reasoning = '';
    });
    try {
      final stream = client.ssePostEvents(
        ApiRoutes.inspireGenerate,
        expectedBinding: binding,
        requireComplete: true,
        beforeSend: () async => check(),
        body: {
          'idea': prompt,
          'model': model,
          if (useLore) ...{
            'book': lease.book,
            'chapter_id': lease.chapter,
            'context_strategy': strategy.name,
          },
        },
      );
      await for (final evt in stream) {
        check();
        if (evt.type == SseEventType.content) {
          setState(() => _result += evt.content);
        } else if (evt.type == SseEventType.reasoning) {
          setState(() => _reasoning += evt.content);
        } else if (evt.type == SseEventType.error) {
          throw StateError('回复中断');
        } else if (evt.type == SseEventType.done) {
          if (_result.trim().isEmpty) throw StateError('未收到正文');
          setState(() => _complete = true);
          break;
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() => _problem = '未收到完整片段。请检查写作引擎和模型服务，费用以服务方记录为准。');
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  /// 将当前生成结果保存为设定文件
  Future<void> _saveAsSetting() async {
    final lease = EditorRequestLease(ref);
    final result = _result;
    final bookId = ref.read(currentBookProvider);
    if (bookId == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('请先在首页选择一本书')));
      }
      return;
    }
    if (!_complete || _source?.isCurrent != true || _result.isEmpty) return;

    final messenger = ScaffoldMessenger.of(context);
    final now = DateTime.now();
    final dateStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final defaultName = '灵感_$dateStr.md';
    var nameInput = defaultName;

    final fileName = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('保存为设定'),
          content: TextFormField(
            initialValue: defaultName,
            onChanged: (value) => nameInput = value,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '文件名',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final name = nameInput.trim();
                if (name.isNotEmpty) {
                  Navigator.pop(ctx, name);
                }
              },
              child: const Text('保存'),
            ),
          ],
        );
      },
    );

    if (fileName == null ||
        !lease.isCurrent ||
        _source?.isCurrent != true ||
        _result != result) {
      return;
    }
    final ok = await localDataSource.createSettingFile(
      bookId,
      fileName,
      result,
    );
    if (!lease.isCurrent) return;
    if (ok) {
      ref.invalidate(settingsFilesProvider);
      ref.invalidate(unitSettingsProvider);
      messenger.showSnackBar(SnackBar(content: Text('已保存到设定集 · $fileName')));
    } else {
      messenger.showSnackBar(
        const SnackBar(content: Text('未能保存，请检查文件名或换个名字。')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ready = ref.watch(engineReadyProvider);
    ref.listen(currentBookProvider, (_, _) {
      _useLore = false;
      _source = null;
      _promptController.clear();
    });
    ref.listen(engineReadyProvider, (_, connected) {
      _historyRevision++;
      _history = [];
      _historyUnavailable = false;
      if (connected) _loadHistory();
    });
    final book = ref.watch(currentBookProvider);
    final chapter = ref.watch(currentChapterProvider);
    final model = ref.watch(selectedModelProvider);
    final strategy = ref.watch(aiContextStrategyProvider);
    final hasChapter = book != null && chapter != null;
    final hasResult = _source?.isCurrent == true && _result.isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('灵感簿')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 36, 24, 48),
            children: [
              Text(
                '从哪里写起？',
                style: theme.textTheme.headlineLarge?.copyWith(
                  fontFamily: 'SimSun',
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _promptController,
                readOnly: _generating,
                minLines: 4,
                maxLines: 10,
                decoration: InputDecoration(
                  hintText: '比如，末班船离岸了，岸上却还有一只行李箱。',
                  fillColor: theme.colorScheme.surface,
                  contentPadding: const EdgeInsets.all(20),
                ),
              ),
              if (hasChapter)
                CheckboxListTile(
                  value: _useLore,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  onChanged:
                      _generating
                          ? null
                          : (v) => setState(() => _useLore = v ?? false),
                  title: Text(
                    '参考《$book》中的设定',
                    style: theme.textTheme.bodyMedium,
                  ),
                  subtitle: Text(
                    _useLore
                        ? '引擎会收到「$chapter」的章节编号，可能将关联设定发给模型。参考范围为${strategy.label}。'
                        : '关闭时，不附作品和章节编号。',
                  ),
                ),
              const SizedBox(height: 14),
              Text(
                ready
                    ? '点子由本机写作引擎转交给 $model。引擎会在本机记录点子和返回片段。'
                    : '写作引擎未连接。连接后就能试写。',
                style: theme.textTheme.bodySmall,
              ),
              if (!ready)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => showUserCenter(context, ref),
                    icon: const Icon(Icons.link, size: 18),
                    label: const Text('连接写作引擎'),
                  ),
                ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _promptController,
                  builder:
                      (context, v, _) => FilledButton.icon(
                        onPressed:
                            !ready ||
                                    model.trim().isEmpty ||
                                    _generating ||
                                    v.text.trim().isEmpty ||
                                    !v.composing.isCollapsed
                                ? null
                                : _generate,
                        icon: Icon(
                          _generating
                              ? Icons.more_horiz
                              : Icons.lightbulb_outline,
                          size: 18,
                        ),
                        label: Text(_generating ? '正在试写…' : '发送并试写'),
                      ),
                ),
              ),
              if (_problem != null)
                Text(
                  _problem!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              if (_reasoning.isNotEmpty && _source?.isCurrent == true)
                ExpansionTile(
                  title: const Text('模型附注'),
                  children: [SelectableText(_reasoning)],
                ),
              if (hasResult) ...[
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 18),
                Text(
                  _complete
                      ? '试写片段'
                      : _generating
                      ? '正在写'
                      : '未完成的片段',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 14),
                SelectableText(
                  _result,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontFamily: 'SimSun',
                    height: 1.95,
                  ),
                ),
                if (_complete)
                  Wrap(
                    alignment: WrapAlignment.end,
                    children: [
                      TextButton.icon(
                        onPressed: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          await Clipboard.setData(ClipboardData(text: _result));
                          if (mounted) {
                            messenger.showSnackBar(
                              const SnackBar(content: Text('已复制，可回到正文粘贴。')),
                            );
                          }
                        },
                        icon: const Icon(Icons.copy_outlined),
                        label: const Text('复制片段'),
                      ),
                      if (book != null)
                        TextButton.icon(
                          onPressed: _saveAsSetting,
                          icon: const Icon(Icons.bookmark_outline),
                          label: const Text('保存为设定'),
                        ),
                    ],
                  ),
              ],
              const SizedBox(height: 34),
              const Divider(),
              const SizedBox(height: 18),
              Text(
                '往日灵感',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontFamily: 'SimSun',
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              if (_history.isEmpty)
                Text(
                  !ready
                      ? '连接写作引擎后可查看往日灵感。'
                      : _historyUnavailable
                      ? '暂时读不到本机记录。'
                      : '还没有灵感记录。',
                  style: theme.textTheme.bodySmall,
                ),
              for (final item in _history)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  expandedAlignment: Alignment.centerLeft,
                  expansionAnimationStyle: AnimationStyle(
                    duration:
                        MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : Motion.medium,
                  ),
                  title: Text(
                    (item['idea'] ?? item['prompt'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    (item['created_at'] ?? '').toString().split('T').first,
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: SelectableText((item['result'] ?? '').toString()),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
