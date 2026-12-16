import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/api/api_client.dart';
import 'package:shufang_flutter/api/api_routes.dart';
import 'package:shufang_flutter/pages/inspire_page.dart';
import 'package:shufang_flutter/store/editor_store.dart';
import 'package:shufang_flutter/store/local_data_source.dart';

class _LoopbackHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (uri) {
          if (uri.host != '127.0.0.1') {
            throw StateError('This fixture only permits loopback HTTP');
          }
          return 'DIRECT';
        };
}

Future<void> _pumpUntil(WidgetTester tester, Finder expected) async {
  final deadline = DateTime.now().add(const Duration(seconds: 6));
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump();
    if (expected.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  expect(expected, findsOneWidget);
}

void main() {
  test(
    'new settings stay inside the book and never overwrite a namesake',
    () async {
      final root = await Directory.systemTemp.createTemp('folio-setting-');
      localDataSource.selectWorkspace(root.path, isPrimary: false);
      try {
        expect(
          await localDataSource.createSettingFile('合成', '../稿件', '内容'),
          isFalse,
        );
        expect(
          await localDataSource.createSettingFile('..', '越界', '内容'),
          isFalse,
        );
        final results = await Future.wait([
          for (final value in ['甲', '乙'])
            localDataSource.createSettingFile('合成', '来信', value),
        ]);
        expect(results.where((r) => r), hasLength(1));
        final original = await localDataSource.readSetting('合成', '来信');
        expect(original, results.first ? '甲' : '乙');
        expect(
          await localDataSource.createSettingFile('合成', '来信.md', '丙'),
          isFalse,
        );
        expect(await localDataSource.readSetting('合成', '来信'), original);
      } finally {
        localDataSource.clearUser();
        await root.delete(recursive: true);
      }
    },
  );

  testWidgets('narrow offline inspiration keeps writing local', (tester) async {
    tester.view.physicalSize = const Size(350, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          engineReadyProvider.overrideWithValue(false),
          currentBookProvider.overrideWith((ref) => '甲'),
          currentChapterProvider.overrideWith((ref) => '开篇'),
        ],
        child: const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: InspirePage(),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '合成点子');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.ancestor(
              of: find.text('发送并试写'),
              matching: find.byWidgetPredicate((w) => w is FilledButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(find.textContaining('写作引擎未连接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inspiration sends chapter references only when selected', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        final root = await Directory.systemTemp.createTemp('folio-inspire-');
        localDataSource.selectWorkspace(root.path, isPrimary: false);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final client = ApiClient.at(
          Uri.parse('http://127.0.0.1:${server.port}'),
        );
        final requests = <Map<String, dynamic>>[];
        final operations = <String>[];
        final identity = {
          'product': 'shufang',
          'protocol_version': 1,
          'instance_id': 'a' * 32,
          'workspace_id': 'b' * 64,
          'workspace_root': await root.resolveSymbolicLinks(),
          'capabilities': {
            'workspace_api': {'available': true, 'reason': 'configured'},
          },
        };
        server.listen((request) async {
          final response = request.response;
          final path = request.uri.path;
          operations.add('${request.method} $path');
          if (path == ApiRoutes.inspireGenerate) {
            final body = await utf8.decoder.bind(request).join();
            requests.add(jsonDecode(body) as Map<String, dynamic>);
            final complete = requests.length == 1;
            response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            final chunk = jsonEncode({
              'type': 'content',
              'content': complete ? '合成的完整片段。' : '合成的截断片段。',
            });
            response.write('data: $chunk\n\n');
            if (complete) response.write('data: [DONE]\n\n');
          } else {
            response.headers.contentType = ContentType.json;
            switch (path) {
              case '/api/ping':
                response.write(jsonEncode({'status': 'ok'}));
              case '/api/auth/token':
                response.write(
                  jsonEncode({
                    'code': 0,
                    'data': {'token': 'fixture-token'},
                  }),
                );
              case '/api/engine/capabilities':
                response.write(jsonEncode({'code': 0, 'data': identity}));
              case ApiRoutes.inspireHistory:
                response.write(
                  jsonEncode({
                    'code': 0,
                    'data': {
                      'history': [
                        {'idea': '以前的合成点子', 'result': '合成记录'},
                      ],
                    },
                  }),
                );
              default:
                response.statusCode = HttpStatus.notFound;
            }
          }
          await response.close();
        });
        try {
          await client.init();
          expect(client.canUseWorkspace, isTrue);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                inspireClientProvider.overrideWithValue(client),
                engineReadyProvider.overrideWithValue(true),
                currentBookProvider.overrideWith((ref) => 'fixture-book'),
                currentChapterProvider.overrideWith((ref) => 'fixture-chapter'),
                selectedModelProvider.overrideWith((ref) => 'fixture-model'),
              ],
              child: const MaterialApp(home: InspirePage()),
            ),
          );
          await _pumpUntil(tester, find.text('以前的合成点子'));

          final checkbox = find.byType(CheckboxListTile);
          final send = find.text('发送并试写');
          expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
          await tester.enterText(find.byType(TextField), '第一条合成点子');
          await tester.pump();
          await tester.tap(send);
          await tester.tap(send);
          await _pumpUntil(tester, find.text('复制片段'));
          expect(find.text('合成的完整片段。'), findsOneWidget);
          expect(find.text('保存为设定'), findsOneWidget);
          expect(requests, [
            {'idea': '第一条合成点子', 'model': 'fixture-model'},
          ]);

          await tester.tap(checkbox);
          await tester.pump();
          expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
          await tester.enterText(find.byType(TextField), '第二条合成点子');
          await tester.pump();
          await tester.tap(send);
          await _pumpUntil(tester, find.text('未完成的片段'));

          expect(find.text('合成的截断片段。'), findsOneWidget);
          expect(find.textContaining('未收到完整片段'), findsOneWidget);
          expect(find.text('复制片段'), findsNothing);
          expect(find.text('保存为设定'), findsNothing);
          expect(requests, hasLength(2));
          expect(requests.last, containsPair('idea', '第二条合成点子'));
          expect(requests.last, containsPair('book', 'fixture-book'));
          expect(requests.last, containsPair('chapter_id', 'fixture-chapter'));
          expect(requests.last, contains('context_strategy'));
          expect(
            operations.where(
              (operation) => operation.contains('/api/inspire/'),
            ),
            [
              'GET ${ApiRoutes.inspireHistory}',
              'POST ${ApiRoutes.inspireGenerate}',
              'POST ${ApiRoutes.inspireGenerate}',
            ],
          );
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          client.close();
          await server.close(force: true);
          localDataSource.clearUser();
          await root.delete(recursive: true);
        }
      }, _LoopbackHttpOverrides()),
    );
  });
}
