import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/external_suggestions.dart';
import '../store/editor_store.dart';

void showExternalSuggestions(BuildContext context, WidgetRef ref) {
  final editor = ref.read(editorControllerProvider);
  if (editor == null) return;
  final address = editor.address;
  final snapshot = editor.controller.text;
  final pending = readSuggestions(address);
  showDialog<void>(
    context: context,
    builder:
        (context) => Consumer(
          builder: (context, ref, _) {
            final current = ref.watch(editorControllerProvider);
            final valid =
                current == editor &&
                ref.watch(storageRootProvider) == address.root &&
                ref.watch(currentBookProvider) == address.book &&
                ref.watch(currentChapterProvider) == address.chapter;
            return AlertDialog(
              title: const Text('外部建议'),
              insetPadding: const EdgeInsets.all(16),
              content: SizedBox(
                width: 580,
                height: 490,
                child:
                    !valid
                        ? const Text('章节已切换，请重新打开。')
                        : ValueListenableBuilder<TextEditingValue>(
                          valueListenable: editor.controller,
                          builder: (context, value, _) {
                            if (value.text != snapshot) {
                              return const Text('正文已变化，请重新打开。');
                            }
                            return FutureBuilder<List<ExternalSuggestion>>(
                              future: pending,
                              builder: (context, result) {
                                if (result.hasError) {
                                  return const Text(
                                    '无法读取建议。请核对章节、文件大小和 JSON 格式。',
                                  );
                                }
                                if (!result.hasData) {
                                  return const Center(
                                    child: CircularProgressIndicator(),
                                  );
                                }
                                final items = result.data!;
                                return ListView.builder(
                                  itemCount: items.length + 1,
                                  itemBuilder: (context, i) {
                                    if (i == 0) {
                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            items.isEmpty
                                                ? '本章暂无建议。将文件放到下方位置，再重新打开。'
                                                : '本章共 ${items.length} 条，按当前正文核对。选中文字即可复制。',
                                          ),
                                          ExpansionTile(
                                            initiallyExpanded: items.isEmpty,
                                            title: const Text('助手技能与本章投递地址'),
                                            children: [
                                              const Text(
                                                '把技能复制给本机助手，再告诉它要处理哪本书、哪一章。复制内容只含通用说明，不含正文和投递地址。已有建议不会被覆盖。',
                                              ),
                                              TextButton.icon(
                                                icon: const Icon(
                                                  Icons.copy_rounded,
                                                ),
                                                label: const Text('复制书坊技能'),
                                                onPressed: () async {
                                                  final messenger =
                                                      ScaffoldMessenger.of(
                                                        context,
                                                      );
                                                  var message =
                                                      '已复制，可粘贴给助手或保存为 SKILL.md';
                                                  try {
                                                    final skill = await rootBundle
                                                        .loadString(
                                                          '.agents/skills/shufang-suggestions/SKILL.md',
                                                        );
                                                    await Clipboard.setData(
                                                      ClipboardData(
                                                        text: skill,
                                                      ),
                                                    );
                                                  } catch (_) {
                                                    message = '复制失败，请检查剪贴板后重试。';
                                                  }
                                                  if (context.mounted) {
                                                    messenger.showSnackBar(
                                                      SnackBar(
                                                        content: Text(message),
                                                      ),
                                                    );
                                                  }
                                                },
                                              ),
                                              SelectableText(
                                                suggestionsPath(address),
                                              ),
                                            ],
                                          ),
                                        ],
                                      );
                                    }
                                    final item = items[i - 1];
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Divider(height: 30),
                                        Text(
                                          '$i · ${anchorStatus(snapshot, item.before)}',
                                          style:
                                              Theme.of(
                                                context,
                                              ).textTheme.labelLarge,
                                        ),
                                        const SizedBox(height: 8),
                                        SelectableText('原句　${item.before}'),
                                        const SizedBox(height: 8),
                                        SelectableText('建议　${item.after}'),
                                        const SizedBox(height: 8),
                                        SelectableText('理由　${item.reason}'),
                                      ],
                                    );
                                  },
                                );
                              },
                            );
                          },
                        ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('回到正文'),
                ),
              ],
            );
          },
        ),
  );
}
