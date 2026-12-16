import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 覆盖三件事：
///  1. 带工具的流式补全能逐块吐出思考与正文，并把 tool_calls 增量拼成完整调用；
///  2. 工具参数别名归一（file_path/file/filename → path）；
///  3. 真缺参时给出可照抄的重试提示，而不是一句「缺少参数」。
void main() {
  group('带工具的流式补全', () {
    test('逐块回调 reasoning/content，并拼装被切碎的 tool_calls', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final List<String> sse = <String>[
        'data: {"choices":[{"delta":{"reasoning_content":"先看"}}]}',
        'data: {"choices":[{"delta":{"reasoning_content":"目录。"}}]}',
        'data: {"choices":[{"delta":{"content":"我来写文件"}}]}',
        'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","function":{"name":"fs_write","arguments":"{\\"path\\":\\"lib/a"}}]}}]}',
        'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":".dart\\",\\"content\\":\\"x\\"}"}}]}}]}',
        'data: [DONE]',
      ];
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        for (final String line in sse) {
          req.response.write('$line\n\n');
          await req.response.flush();
        }
        await req.response.close();
      });

      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelClient client =
          ModelClient(secrets: secrets, logger: Logger());
      final ModelConfig cfg = ModelConfig(
        id: 'mock',
        name: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKeyRef: 'k',
        modelId: 'deepseek-v4-pro',
        timeout: const Duration(seconds: 10),
      );

      final StringBuffer reasons = StringBuffer();
      final StringBuffer contents = StringBuffer();
      int reasonChunks = 0;
      final CompletionResult r = await client.completeWithToolsStreaming(
        cfg,
        '写个文件',
        systemPrompt: 'sys',
        tools: <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'function',
            'function': <String, dynamic>{'name': 'fs_write'},
          },
        ],
        onReasoning: (String d) {
          reasonChunks++;
          reasons.write(d);
        },
        onContent: (String d) => contents.write(d),
      );

      expect(reasonChunks, 2);
      expect(reasons.toString(), '先看目录。');
      expect(contents.toString(), '我来写文件');
      expect(r.reasoning, '先看目录。');
      expect(r.text, '我来写文件');
      expect(r.toolCalls, hasLength(1));
      expect(r.toolCalls.first.name, 'fs_write');
      expect(r.toolCalls.first.id, 'call_a');
      expect(r.toolCalls.first.arguments['path'], 'lib/a.dart');
      expect(r.toolCalls.first.arguments['content'], 'x');

      await server.close(force: true);
    });

    test('上游报错时不吞掉状态码', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 400;
        req.response.write('{"error":"bad tools"}');
        await req.response.close();
      });
      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelClient client =
          ModelClient(secrets: secrets, logger: Logger());
      final ModelConfig cfg = ModelConfig(
        id: 'mock',
        name: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKeyRef: 'k',
        modelId: 'm',
        timeout: const Duration(seconds: 10),
        maxRetries: 0,
      );
      await expectLater(
        client.completeWithToolsStreaming(cfg, 'hi'),
        throwsA(isA<ModelCallException>()),
      );
      await server.close(force: true);
    });
  });

  group('子 Agent 实时流', () {
    test('思考按分片上报为 reasoning_delta，本轮结束时收尾成完整 reasoning', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      int round = 0;
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        round += 1;
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        if (round == 1) {
          for (final String piece in <String>['先读目录，', '再写文件。']) {
            req.response.write(
                'data: {"choices":[{"delta":{"reasoning_content":"$piece"}}]}\n\n');
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
          req.response.write(
              'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"fs_write","arguments":"{\\"content\\":\\"x\\"}"}}]}}]}\n\n');
        } else {
          req.response
              .write('data: {"choices":[{"delta":{"content":"已处理完成。"}}]}\n\n');
        }
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
      });

      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelManager models =
          ModelManager(secrets: SecretStoreRef(secrets));
      await models.configure(
        id: 'loop',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        modelId: 'mock',
        apiKey: 'sk-test',
        maxRetries: 0,
      );
      final AgentToolRegistry reg = AgentToolRegistry();
      reg.registerLocal(
        name: 'fs.write',
        description: '写文件',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'path': <String, dynamic>{'type': 'string'},
            'content': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['path', 'content'],
        },
        handler: (Map<String, dynamic> args, {CancelToken? cancel}) async =>
            <String, dynamic>{'ok': true},
      );
      final MessageBus bus = MessageBus();
      final List<Map<String, dynamic>> acts = <Map<String, dynamic>>[];
      final StreamSubscription<AgentMessage> sub =
          bus.subscribe('all').listen((AgentMessage m) {
        final Object? a = m.payload['activity'];
        if (a is Map) acts.add(Map<String, dynamic>.from(a));
      });
      final SubAgent agent = SubAgent(
        id: 'sub-code',
        role: 'code',
        description: '写文件',
        bus: bus,
        models: models,
        logger: Logger(),
        modelConfigId: 'loop',
        toolRegistry: reg,
      );
      final AgentResult r = await agent.execute(AgentTask(
        id: 't1',
        title: '写文件',
        description: '新建 a.txt',
        role: 'code',
      ));
      await sub.cancel();

      expect(r.ok, isTrue, reason: '${r.error}');
      final List<Map<String, dynamic>> deltas = acts
          .where((Map<String, dynamic> a) => a['kind'] == 'reasoning_delta')
          .toList();
      expect(deltas.length, greaterThanOrEqualTo(1));
      expect(deltas.map((Map<String, dynamic> a) => a['text']).join(),
          contains('先读目录'));
      expect(acts.any((Map<String, dynamic> a) => a['kind'] == 'reasoning'),
          isTrue);
      final Iterable<Map<String, dynamic>> results =
          acts.where((Map<String, dynamic> a) => a['kind'] == 'tool_result');
      expect(results, isNotEmpty);
      expect(results.first['ok'], isFalse);
      expect((results.first['text'] ?? '').toString(), contains('path'));

      await server.close(force: true);
    });
  });

  group('工具参数归一与缺参提示', () {
    late AgentToolRegistry reg;
    late Map<String, dynamic> lastArgs;

    setUp(() {
      lastArgs = <String, dynamic>{};
      reg = AgentToolRegistry();
      reg.registerLocal(
        name: 'fs.write',
        description: '写文件',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'path': <String, dynamic>{'type': 'string'},
            'content': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['path', 'content'],
        },
        handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
          lastArgs = args;
          return <String, dynamic>{'ok': true, 'path': args['path']};
        },
      );
    });

    test('file_path 别名会被映射成 path', () async {
      final ToolInvocationResult r = await reg.invoke(ToolCall(
        'c1',
        'fs.write',
        <String, dynamic>{
          'file_path': './lib/main.dart',
          'content': 'void main(){}'
        },
      ));
      expect(r.ok, isTrue);
      expect(lastArgs['path'], 'lib/main.dart');
    });

    test('整层包在 arguments 里也能展开', () async {
      final ToolInvocationResult r = await reg.invoke(ToolCall(
        'c2',
        'fs.write',
        <String, dynamic>{
          'arguments': <String, dynamic>{
            'filename': 'a.txt',
            'text': 'hello',
          },
        },
      ));
      expect(r.ok, isTrue);
      expect(lastArgs['path'], 'a.txt');
      expect(lastArgs['content'], 'hello');
    });

    test('真缺 path 时给出可直接照抄的提示', () async {
      final ToolInvocationResult r = await reg.invoke(ToolCall(
        'c3',
        'fs.write',
        <String, dynamic>{'content': 'x'},
      ));
      expect(r.ok, isFalse);
      expect(r.error, contains('path'));
      expect(r.error, contains('content'));
      expect(r.error, contains('fs.write'));
      expect(lastArgs, isEmpty);
    });

    test('流式增量合并成一行，最终事件覆盖并去掉 streaming 标记', () {
      final List<Map<String, dynamic>> list = <Map<String, dynamic>>[];
      mergeActivity(list, <String, dynamic>{
        'kind': 'reasoning_start',
        'task_id': 't1',
        'round': 1,
      });
      mergeActivity(list, <String, dynamic>{
        'kind': 'reasoning_delta',
        'task_id': 't1',
        'round': 1,
        'text': '先看',
      });
      mergeActivity(list, <String, dynamic>{
        'kind': 'reasoning_delta',
        'task_id': 't1',
        'round': 1,
        'text': '先看目录。',
      });
      expect(list, hasLength(1));
      expect(list.single['text'], '先看目录。');
      expect(list.single['streaming'], isTrue);

      mergeActivity(list, <String, dynamic>{
        'kind': 'reasoning',
        'task_id': 't1',
        'round': 1,
        'text': '先看目录。',
      });
      expect(list, hasLength(1));
      expect(list.single.containsKey('streaming'), isFalse);

      // 下一轮另起一行，不会覆盖上一轮。
      mergeActivity(list, <String, dynamic>{
        'kind': 'reasoning_delta',
        'task_id': 't1',
        'round': 2,
        'text': '第二轮',
      });
      expect(list, hasLength(2));

      // 列表里没有匹配行时也不能越界（曾在网页端真实触发 RangeError）。
      final List<Map<String, dynamic>> empty = <Map<String, dynamic>>[];
      mergeActivity(empty, <String, dynamic>{
        'kind': 'reasoning',
        'task_id': 'x',
        'round': 1,
        'text': 'a'
      });
      mergeActivity(empty, <String, dynamic>{
        'kind': 'message',
        'task_id': 'x',
        'round': 1,
        'text': 'b'
      });
      mergeActivity(empty, <String, dynamic>{
        'kind': 'thinking',
        'task_id': 'x',
        'round': 1,
        'text': 'c'
      });
      expect(empty, hasLength(3));

      // 只有一行其它类型时再收到完整 reasoning：旧实现会 list[-1] 越界。
      final List<Map<String, dynamic>> one = <Map<String, dynamic>>[
        <String, dynamic>{
          'kind': 'thinking',
          'task_id': 'y',
          'round': 1,
          'text': 't'
        },
      ];
      mergeActivity(one, <String, dynamic>{
        'kind': 'reasoning',
        'task_id': 'y',
        'round': 1,
        'text': 'r'
      });
      expect(one, hasLength(2));
    });
  });
}
