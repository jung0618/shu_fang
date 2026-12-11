import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/api/api_client.dart';
import 'package:shufang_flutter/services/chapter_save_queue.dart';
import 'package:shufang_flutter/services/writing_preferences.dart';
import 'package:shufang_flutter/store/editor_store.dart';
import 'package:shufang_flutter/store/local_data_source.dart';
import 'package:shufang_flutter/store/local_prefs.dart';
import 'package:shufang_flutter/widgets/writing_practice_dialog.dart';

import 'support/practice_fixture.dart';

class _LoopbackOnly extends HttpOverrides {
  final Future<ConnectionTask<Socket>> Function(Uri) connect;

  _LoopbackOnly(this.connect);

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (uri) {
          if (uri.host != '127.0.0.1') {
            throw StateError('Loopback fixture only');
          }
          return 'DIRECT';
        }
        ..connectionFactory = (uri, _, __) => connect(uri);
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(
    finder,
    findsWidgets,
    reason: tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((widget) => widget.data)
        .join(' | '),
  );
}

void main() {
  testWidgets(
    'tutor previews, cancels, and prevents sending a revoked choice',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1080, 1100);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      Completer<void>? connectionStarted;
      Completer<void>? resumeConnection;
      await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(
          () async {
            final root = await Directory.systemTemp.createTemp(
              'tutor-preview-',
            );
            final server = await HttpServer.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            final controller = TextEditingController(text: fixturePassage)
              ..selection = TextSelection(
                baseOffset: 0,
                extentOffset: fixturePassage.length,
              );
            const preference = '让动作表达迟疑';
            final requests = <String>[];
            server.listen((request) async {
              requests.add(await utf8.decoder.bind(request).join());
              request.response.headers.contentType = ContentType(
                'text',
                'event-stream',
                charset: 'utf-8',
              );
              final feedback = jsonEncode({
                'observations': practiceFixture(root.path)['feedback'],
              });
              final chunk = jsonEncode({
                'choices': [
                  {
                    'delta': {'content': feedback},
                    'finish_reason': null,
                  },
                ],
              });
              final stop = jsonEncode({
                'choices': [
                  {'delta': <String, String>{}, 'finish_reason': 'stop'},
                ],
              });
              request.response.write(
                'data: $chunk\n\ndata: $stop\n\ndata: [DONE]\n\n',
              );
              await request.response.close();
            });
            try {
              apiClient.disconnect();
              localDataSource.selectWorkspace(root.path, isPrimary: false);
              await PrefsController.update(
                UserPrefs(
                  currentProvider: 'local-fixture',
                  selectedModel: 'fixture-local',
                  apiProviders: {
                    'local-fixture': {
                      'api_key_plain': 'synthetic-key',
                      'base_url': 'http://127.0.0.1:${server.port}',
                    },
                  },
                ),
              );
              await writePracticeFixture(root.path);
              final initial = await WritingPreferenceStore.confirm(
                root: root.path,
                book: '测试作品',
                expectedVersion: 0,
                sourceCaseId: 'practice-100',
                text: preference,
              );
              await tester.pumpWidget(
                ProviderScope(
                  overrides: [
                    currentBookProvider.overrideWith((_) => '测试作品'),
                    currentChapterProvider.overrideWith((_) => '第一章'),
                    editorControllerProvider.overrideWith(
                      (_) => (
                        address: ChapterAddress(root.path, '测试作品', '第一章'),
                        controller: controller,
                      ),
                    ),
                  ],
                  child: MaterialApp(
                    home: Scaffold(
                      body: Consumer(
                        builder:
                            (context, ref, child) => TextButton(
                              onPressed:
                                  () => showWritingPracticeDialog(context, ref),
                              child: const Text('打开练笔'),
                            ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.tap(find.text('打开练笔'));
              final generate = find.widgetWithText(TextButton, '获取原句反馈');
              final ready = find.byWidgetPredicate(
                (widget) =>
                    widget is TextButton &&
                    widget.onPressed != null &&
                    widget.child is Text &&
                    (widget.child as Text).data == '获取原句反馈',
              );
              await _waitFor(tester, ready);
              await tester.pumpAndSettle();
              await tester.tap(generate);
              final preview = find.text('核对这次发送的内容');
              await _waitFor(tester, preview);
              await tester.pump(const Duration(milliseconds: 300));
              expect(
                find.text('直连模型服务 http://127.0.0.1:${server.port}'),
                findsOneWidget,
              );
              expect(find.text('模型 fixture-local'), findsOneWidget);
              expect(find.text('已确认偏好 · $preference'), findsOneWidget);
              expect(requests, isEmpty);
              await tester.tap(find.text('返回检查'));
              await tester.pumpAndSettle();
              expect(requests, isEmpty);

              await tester.tap(generate);
              await _waitFor(tester, preview);
              await tester.pump(const Duration(milliseconds: 300));
              final revoked = await WritingPreferenceStore.revoke(
                root: root.path,
                book: '测试作品',
                expectedVersion: initial.version,
                id: initial.active.single.id,
              );
              await tester.tap(find.text('确认发送'));
              await _waitFor(tester, ready);
              await tester.pumpAndSettle();
              expect(preview, findsNothing);
              expect(requests, isEmpty);
              final confirmedAgain = await WritingPreferenceStore.confirm(
                root: root.path,
                book: '测试作品',
                expectedVersion: revoked.version,
                sourceCaseId: 'practice-100',
                text: preference,
              );

              await tester.tap(generate);
              await _waitFor(tester, preview);
              await tester.pump(const Duration(milliseconds: 300));
              final started = connectionStarted = Completer<void>();
              resumeConnection = Completer<void>();
              await tester.tap(find.text('确认发送'));
              await started.future.timeout(const Duration(seconds: 5));
              final revokedWhileConnecting =
                  await WritingPreferenceStore.revoke(
                    root: root.path,
                    book: '测试作品',
                    expectedVersion: confirmedAgain.version,
                    id: confirmedAgain.active.single.id,
                  );
              resumeConnection!.complete();
              await _waitFor(tester, ready);
              await tester.pumpAndSettle();
              expect(requests, isEmpty);
              final restored = await WritingPreferenceStore.confirm(
                root: root.path,
                book: '测试作品',
                expectedVersion: revokedWhileConnecting.version,
                sourceCaseId: 'practice-100',
                text: preference,
              );

              await tester.tap(generate);
              await _waitFor(tester, preview);
              await tester.pump(const Duration(milliseconds: 300));
              await tester.tap(find.text('确认发送'));
              await _waitFor(tester, find.text('「他把杯子推远」'));
              expect(requests, hasLength(1));
              expect(requests.single, contains(preference));

              final revision = find.byWidgetPredicate(
                (widget) =>
                    widget is TextField &&
                    widget.decoration?.labelText == '自己改一版（保存在练习记录中）',
              );
              await WritingPreferenceStore.revoke(
                root: root.path,
                book: '测试作品',
                expectedVersion: restored.version,
                id: restored.active.single.id,
              );
              final compare = find.widgetWithText(TextButton, '复看我的改稿');
              final list =
                  find
                      .descendant(
                        of: find.byType(ListView),
                        matching: find.byType(Scrollable),
                      )
                      .first;
              await tester.scrollUntilVisible(revision, 220, scrollable: list);
              await tester.enterText(revision, '他碰了碰杯沿，又收回手。');
              await tester.scrollUntilVisible(compare, 220, scrollable: list);
              await tester.tap(compare);
              final compareReady = find.byWidgetPredicate(
                (widget) =>
                    widget is TextButton &&
                    widget.onPressed != null &&
                    widget.child is Text &&
                    (widget.child as Text).data == '复看我的改稿',
              );
              await tester.pump();
              await _waitFor(tester, compareReady);
              await tester.drag(list, const Offset(0, -250));
              await tester.pump(const Duration(milliseconds: 300));
              final changed = find.textContaining('作品方向或已确认偏好已变更');
              await _waitFor(tester, changed);
              expect(requests, hasLength(1));
              expect(preview, findsNothing);
            } finally {
              if (resumeConnection case final resume?
                  when !resume.isCompleted) {
                resume.complete();
              }
              await tester.pumpWidget(const SizedBox.shrink());
              controller.dispose();
              await server.close(force: true);
              await PrefsController.update(UserPrefs.defaults);
              localDataSource.clearUser();
              await root.delete(recursive: true);
            }
          },
          _LoopbackOnly((uri) async {
            if (connectionStarted case final started?) {
              connectionStarted = null;
              started.complete();
              await resumeConnection!.future;
            }
            return Socket.startConnect(uri.host, uri.port);
          }),
        ),
      );
    },
  );
}
