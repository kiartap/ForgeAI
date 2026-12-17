import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 这一组测试盯的是「同一个模型，在别处聪明、在这里变笨」的工程成因：
///  1. 输出被 max_tokens 截断 → 正文断在半句、工具参数 JSON 断在半截；
///  2. 参数残缺被静默当成 `{}` 去执行 → 看起来像"模型总忘记写 path"；
///  3. 思考模型被强塞 temperature / 思考参数被上游拒绝 → 整轮降级；
///  4. 计划 JSON 被截断 → 整个需求退化成一句模糊任务；
///  5. 子任务之间没有事实交接 → 每一步都在重新摸索。
void main() {
  group('工具参数截断不再静默执行', () {
    test('断在半截的 arguments 标记为 broken，不丢原文', () {
      final ToolCall c = ToolCall.fromJson(<String, dynamic>{
        'id': 'call_1',
        'function': <String, dynamic>{
          'name': 'fs_write',
          'arguments': '{"path":"lib/a.dart","content":"# 很长的一段',
        },
      });
      expect(c.argumentsBroken, isTrue);
      expect(c.arguments, isEmpty);
      expect(c.rawArguments, contains('lib/a.dart'));
    });

    test('合法参数不会被误判', () {
      final ToolCall c = ToolCall.fromJson(<String, dynamic>{
        'id': 'call_2',
        'function': <String, dynamic>{
          'name': 'fs_write',
          'arguments': '{"path":"lib/a.dart","content":"x"}',
        },
      });
      expect(c.argumentsBroken, isFalse);
      expect(c.arguments['path'], 'lib/a.dart');
    });

    test('broken 调用不执行 handler，并给出拆分写入的可执行提示', () async {
      final AgentToolRegistry reg = AgentToolRegistry();
      bool ran = false;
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
          ran = true;
          return <String, dynamic>{'ok': true};
        },
      );
      final ToolInvocationResult r = await reg.invoke(const ToolCall(
        'call_3',
        'fs.write',
        <String, dynamic>{},
        rawArguments: '{"path":"lib/a.dart","content":"断在这',
        argumentsBroken: true,
      ));
      expect(ran, isFalse, reason: '参数残缺时绝不能按空参数真的去写文件');
      expect(r.ok, isFalse);
      final String msg = r.error ?? '';
      expect(msg, contains('截断'));
      expect(msg, contains('没有执行'));
      expect(msg, contains('6000'));
    });
  });

  group('思考模型与请求体', () {
    test('识别思考型模型', () {
      expect(isReasoningModel('deepseek-r1'), isTrue);
      expect(isReasoningModel('qwq-32b'), isTrue);
      expect(isReasoningModel('qwen3-thinking'), isTrue);
      expect(isReasoningModel('gpt-4o'), isFalse);
      expect(isReasoningModel('deepseek-v4-pro'), isFalse);
      expect(isReasoningModel('glm-4.5'), isTrue);
    });

    test('普通模型带 temperature，思考模型不带', () async {
      final List<Map<String, dynamic>> bodies = <Map<String, dynamic>>[];
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final String body = await utf8.decoder.bind(req).join();
        bodies.add(jsonDecode(body) as Map<String, dynamic>);
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.write('data: {"choices":[{"delta":{"content":"ok"}}]}\n\n');
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
      });
      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelClient client =
          ModelClient(secrets: secrets, logger: Logger());

      Future<void> call(String modelId) async {
        final ModelConfig cfg = ModelConfig(
          id: 'mock-$modelId',
          name: 'mock',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          apiKeyRef: 'k',
          modelId: modelId,
          timeout: const Duration(seconds: 10),
          maxRetries: 0,
        );
        await client.completeWithToolsStreaming(cfg, 'hi');
      }

      await call('gpt-4o');
      await call('deepseek-r1');
      await server.close(force: true);

      expect(bodies, hasLength(2));
      expect(bodies[0].containsKey('temperature'), isTrue);
      expect(bodies[1].containsKey('temperature'), isFalse,
          reason: '思考模型被塞 temperature 会被上游静默关掉思考或直接 400');
    });

    test('上游以 400 拒绝思考参数时，剥掉参数重试而不是整轮降级', () async {
      int hits = 0;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final String body = await utf8.decoder.bind(req).join();
        hits++;
        if (body.contains('reasoning_effort')) {
          req.response.statusCode = 400;
          req.response.write('{"error":"unsupported parameter: reasoning_effort"}');
          await req.response.close();
          return;
        }
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.write('data: {"choices":[{"delta":{"content":"好"}}]}\n\n');
        req.response.write('data: [DONE]\n\n');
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
        modelId: 'deepseek-r1',
        thinkingLevel: 'high',
        timeout: const Duration(seconds: 10),
        maxRetries: 2,
      );
      final CompletionResult r =
          await client.completeWithToolsStreaming(cfg, 'hi');
      await server.close(force: true);
      expect(r.text, '好');
      expect(hits, 2);
    });
  });

  group('输出截断', () {
    test('finish_reason=length 被解析为 truncated', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.write(
            'data: {"choices":[{"delta":{"content":"写了一半"}}]}\n\n');
        req.response.write(
            'data: {"choices":[{"delta":{},"finish_reason":"length"}]}\n\n');
        req.response.write('data: [DONE]\n\n');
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
      final CompletionResult r =
          await client.completeWithToolsStreaming(cfg, 'hi');
      await server.close(force: true);
      expect(r.finishReason, 'length');
      expect(r.truncated, isTrue);
    });

    test('正文触顶后子 Agent 自动续写并拼成完整答复', () async {
      int round = 0;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        round++;
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        if (round == 1) {
          req.response.write(
              'data: {"choices":[{"delta":{"content":"前半段。"}}]}\n\n');
          req.response.write(
              'data: {"choices":[{"delta":{},"finish_reason":"length"}]}\n\n');
        } else {
          req.response.write(
              'data: {"choices":[{"delta":{"content":"后半段。"}}]}\n\n');
          req.response.write(
              'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n');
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
        name: 'fs.list',
        description: '列目录',
        inputSchema: <String, dynamic>{'type': 'object'},
        handler: (Map<String, dynamic> args, {CancelToken? cancel}) async =>
            <String, dynamic>{'items': <String>[]},
      );
      final MessageBus bus = MessageBus();
      final SubAgent agent = SubAgent(
        id: 'sub-code',
        role: 'code',
        description: '写说明',
        bus: bus,
        models: models,
        logger: Logger(),
        modelConfigId: 'loop',
        toolRegistry: reg,
      );
      final AgentResult r = await agent.execute(AgentTask(
        id: 't1',
        title: '写说明',
        description: '写一段说明',
        role: 'code',
      ));
      await server.close(force: true);
      expect(r.ok, isTrue, reason: '${r.error}');
      expect(round, greaterThanOrEqualTo(2));
      final String out = (r.output['model_output'] ?? '').toString();
      expect(out, contains('前半段'));
      expect(out, contains('后半段'));
    });
  });

  group('计划被截断时抢救完整任务', () {
    test('丢掉残缺的最后一个任务，保留前面完整的', () {
      const String truncated =
          '{"tasks":[{"title":"搭骨架","description":"建 lib 目录并写入口","role":"code"},'
          '{"title":"写页面","description":"实现首页与样式","role":"code","depends_on":[0]},'
          '{"title":"自测","descript';
      final List<PlanItem> salvaged =
          MasterAgent.salvageTruncatedPlan(truncated);
      expect(salvaged, hasLength(2));
      expect(salvaged[0].title, '搭骨架');
      expect(salvaged[1].dependsOn, <int>[0]);
    });

    test('完整 JSON 不走抢救路径，且截断计划不会退化成单个模糊任务', () {
      final MasterAgent m = MasterAgent(
        id: 'master',
        bus: MessageBus(),
        models: ModelManager(secrets: SecretStoreRef(
            InMemorySecretStore(machineSeed: 'seedseedseedseed'))),
        logger: Logger(),
        queue: TaskQueue(),
      );
      const String truncated =
          '{"tasks":[{"title":"搭骨架","description":"建目录","role":"code"},'
          '{"title":"写页面","description":"实现首页","role":"cod';
      final PlanValidationResult r =
          m.validatePlanText(truncated, fallbackRequirement: '做个页面');
      expect(r.plan.tasks, hasLength(1));
      expect(r.plan.tasks.first.title, '搭骨架');
      expect(r.issues.any((String i) => i.contains('不完整')), isTrue);
    });
  });

  group('任务间事实交接', () {
    test('交接里带上改过的文件、跑过的命令与成败', () {
      final Task t = Task(
          id: 't1', title: '搭骨架', description: '建目录', role: 'code');
      final AgentResult res = AgentResult.success(<String, dynamic>{
        'tool_output': <String, dynamic>{
          'tools_used': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'fs.write',
              'arguments': <String, dynamic>{'path': 'lib/main.dart'},
              'ok': true,
            },
            <String, dynamic>{
              'name': 'terminal.run',
              'arguments': <String, dynamic>{'command': 'flutter analyze'},
              'ok': false,
            },
          ],
        },
        'model_output': '入口文件已创建，静态检查报 2 个警告。',
      });
      final String handoff = MasterAgent.describeHandoff(t, res);
      expect(handoff, contains('搭骨架'));
      expect(handoff, contains('lib/main.dart'));
      expect(handoff, contains('flutter analyze → 失败'));
      expect(handoff, contains('静态检查'));
    });
  });
}
