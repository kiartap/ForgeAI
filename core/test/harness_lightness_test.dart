import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 对照 DeepSeek Harness（dsh）的结论：minimal harness 下同一个模型反而得分更高。
/// 社区的解释很直接——每多塞一份工具说明和规则，模型就多花一份注意力在
/// "我有哪些能力"上，真正推理的预算被挤掉。这里覆盖三条减负：
///  1. 工具 schema 按任务选择性披露；
///  2. 与任务无关的提示词不注入；
///  3. 短需求不再强制先规划、单任务直接带着会话历史执行。
void main() {
  AgentToolRegistry buildRegistry() {
    final AgentToolRegistry reg = AgentToolRegistry();
    void addTool(String name) {
      reg.registerLocal(
        name: name,
        description: '$name 工具',
        inputSchema: <String, dynamic>{'type': 'object'},
        handler: (Map<String, dynamic> args, {CancelToken? cancel}) async =>
            <String, dynamic>{'ok': true},
      );
    }

    for (final String n in <String>[
      'fs.list',
      'fs.read',
      'fs.search',
      'fs.create',
      'fs.write',
      'fs.patch',
      'terminal.run',
      'shot.page',
      'env.list',
      'env.install',
      'skill.list',
      'skill.read',
      'skill.save',
      'mcp.list',
      'mcp.add',
      'mcp.remove',
      'self.status',
    ]) {
      addTool(n);
    }
    return reg;
  }

  group('工具选择性披露', () {
    test('核心工具永远在，相关工具按任务展开', () {
      final AgentToolRegistry reg = buildRegistry();
      final List<String> names = reg
          .selectForTask('给首页截图看看效果')
          .map((RegisteredTool t) => t.name)
          .toList();
      for (final String core in AgentToolRegistry.coreToolNames) {
        expect(names, contains(core));
      }
      expect(names, contains('shot.page'));
      expect(names.length, lessThan(reg.count));
    });

    test('无关任务不会把全部工具塞进去', () {
      final AgentToolRegistry reg = buildRegistry();
      final List<String> names = reg
          .selectForTask('把 lib/a.dart 里的循环改成 map')
          .map((RegisteredTool t) => t.name)
          .toList();
      expect(names.length, lessThanOrEqualTo(8));
      expect(names, contains('fs.write'));
    });

    test('未展开的工具只留名字，仍然可被调用', () async {
      final AgentToolRegistry reg = buildRegistry();
      const String task = '把 lib/a.dart 里的循环改成 map';
      final String omitted = reg.omittedToolNames(task);
      expect(omitted, isNotEmpty);
      expect(omitted, contains('mcp.add'));
      final List<String> shown = reg
          .selectForTask(task)
          .map((RegisteredTool t) => t.name)
          .toList();
      for (final String n in shown) {
        expect(omitted.split('、'), isNot(contains(n)));
      }
      // 没展开 schema 也照样能执行——注册表按名路由，不依赖 schema 是否下发。
      final ToolInvocationResult r = await reg.invoke(
          ToolCall('c1', 'mcp.remove', <String, dynamic>{}));
      expect(r.ok, isTrue, reason: r.error);
    });
  });

  group('提示词按需注入', () {
    test('与看图无关的任务不注入贴图说明，相关任务才注入', () async {
      final List<String> systems = <String>[];
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final String body = await utf8.decoder.bind(req).join();
        final Object? decoded = jsonDecode(body);
        if (decoded is Map && decoded['messages'] is List) {
          for (final Object? m in decoded['messages'] as List) {
            if (m is Map && m['role'] == 'system') {
              systems.add((m['content'] ?? '').toString());
            }
          }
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
      final ModelManager models =
          ModelManager(secrets: SecretStoreRef(secrets));
      await models.configure(
        id: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        modelId: 'mock',
        apiKey: 'sk-test',
        maxRetries: 0,
      );
      final AgentToolRegistry reg = buildRegistry();

      Future<void> run(String title, String desc) async {
        final SubAgent agent = SubAgent(
          id: 'sub-code',
          role: 'code',
          description: '写代码',
          bus: MessageBus(),
          models: models,
          logger: Logger(),
          modelConfigId: 'mock',
          toolRegistry: reg,
        );
        await agent.execute(AgentTask(
          id: 't-$title',
          title: title,
          description: desc,
          role: 'code',
        ));
      }

      await run('改名', '把变量 a 改成 b');
      await run('看图', '看一下这张截图里的报错');
      await server.close(force: true);

      expect(systems, hasLength(2));
      expect(systems[0], isNot(contains('img.view')));
      expect(systems[0], isNot(contains('env.install 装')));
      expect(systems[1], contains('img.view'));
    });
  });

  group('不再强制先规划', () {
    test('短句直接执行', () {
      expect(MasterAgent.looksTrivial('你好'), isTrue);
      expect(MasterAgent.looksTrivial('看下这个报错怎么回事'), isTrue);
      expect(MasterAgent.looksTrivial('帮我把容器重建一下'), isTrue);
      expect(MasterAgent.looksTrivial('实现一个登录页面'), isFalse);
      expect(MasterAgent.looksTrivial('把所有 TODO 逐个修掉'), isFalse);
      expect(
          MasterAgent.looksTrivial(
              '这个需求描述非常长，显然不是一个短句就能交代清楚的任务，需要展开和拆解才行，'
              '而且还得把前后端的接口对齐、把样式统一、最后再补一轮自测'),
          isFalse);
    });

    test('短需求只落一个任务，且不经过 planner', () async {
      int requests = 0;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final String body = await utf8.decoder.bind(req).join();
        requests++;
        // 只有子 Agent 的对话请求会带 tools；planner 的是纯文本补全。
        final Object? decoded = jsonDecode(body);
        final bool hasTools =
            decoded is Map && decoded['tools'] != null;
        expect(hasTools, isTrue, reason: 'planner 不应该被调用');
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        req.response
            .write('data: {"choices":[{"delta":{"content":"好的"}}]}\n\n');
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
      });
      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelManager models =
          ModelManager(secrets: SecretStoreRef(secrets));
      await models.configure(
        id: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        modelId: 'mock',
        apiKey: 'sk-test',
        maxRetries: 0,
      );
      final MessageBus bus = MessageBus();
      final MasterAgent master = MasterAgent(
        id: 'master',
        bus: bus,
        models: models,
        logger: Logger(),
        modelConfigId: 'mock',
        queue: TaskQueue(),
      );
      master.registerSubAgent(SubAgent(
        id: 'sub-code',
        role: 'code',
        description: '写代码',
        bus: bus,
        models: models,
        logger: Logger(),
        modelConfigId: 'mock',
        toolRegistry: buildRegistry(),
      ));
      final AgentResult r =
          await master.execute(AgentTask(id: 'm1', title: '问候', description: '你好', role: 'code'));
      await server.close(force: true);
      expect(requests, 1);
      expect(r.ok, isTrue, reason: r.error);
    });
  });

  group('工具档位', () {
    test('minimal 只下发读写执行几个工具', () {
      final AgentToolRegistry reg = buildRegistry();
      reg.toolMode = 'minimal';
      final List<String> names =
          reg.toolsForTask('随便改个文件').map((RegisteredTool t) => t.name).toList();
      expect(names.toSet(), AgentToolRegistry.minimalToolNames.toSet());
    });

    test('full 全量下发，standard 介于两者之间', () {
      final AgentToolRegistry reg = buildRegistry();
      final int total = reg.all.length;
      reg.toolMode = 'full';
      expect(reg.toolsForTask('截个图').length, total);
      reg.toolMode = 'minimal';
      final int minimal = reg.toolsForTask('截个图').length;
      reg.toolMode = 'standard';
      final int standard = reg.toolsForTask('截个图').length;
      expect(minimal, lessThan(standard));
      expect(standard, lessThan(total));
    });

    test('minimal 下短需求直通，不调用规划', () async {
      int plannerCalls = 0;
      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((HttpRequest req) async {
        final String body = await utf8.decoder.bind(req).join();
        if (body.contains('"tools"') && body.contains('"fs.read"')) plannerCalls++;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'id': 'x',
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'finish_reason': 'stop',
              'message': <String, dynamic>{'role': 'assistant', 'content': '完成'},
            },
          ],
          'usage': <String, dynamic>{'prompt_tokens': 1, 'completion_tokens': 1},
        }));
        await req.response.close();
      });
      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelManager models =
          ModelManager(secrets: SecretStoreRef(secrets));
      await models.configure(
        id: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        modelId: 'mock',
        apiKey: 'sk-test',
        maxRetries: 0,
      );
      final MessageBus bus = MessageBus();
      final AgentToolRegistry reg = buildRegistry();
      reg.toolMode = 'minimal';
      final MasterAgent master = MasterAgent(
        id: 'master',
        bus: bus,
        models: models,
        logger: Logger(),
        modelConfigId: 'mock',
        queue: TaskQueue(),
      )..toolRegistry = reg;
      master.registerSubAgent(SubAgent(
        id: 'sub-code',
        role: 'code',
        description: '写代码',
        bus: bus,
        models: models,
        logger: Logger(),
        modelConfigId: 'mock',
        toolRegistry: reg,
      ));
      final AgentResult r = await master.execute(AgentTask(
          id: 'm2',
          title: '把 a 文件里的一行字改掉',
          description: '把 a.txt 里的 hello 改成 hi，顺便说明你改了哪一行',
          role: 'code'));
      await server.close(force: true);
      expect(plannerCalls, 0);
      expect(r.ok, isTrue, reason: r.error);
    });
  });
}
