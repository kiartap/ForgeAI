/// 插件工具调用回路测试。
///
/// 覆盖：AgentToolRegistry 注册/路由/权限/文本协议；ModelClient 的 function-calling
/// 解析（本地 mock OpenAI 兼容端点，真实 HTTP+JSON）；以及真实插件进程注册工具后，
/// SubAgent 通过工具回路调用插件工具并把结果回灌模型的完整链路。

import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

String get _repoRoot => Directory.current.parent.path;

Future<bool> _waitFor(bool Function() predicate,
    {Duration timeout = const Duration(seconds: 20)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (predicate()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
  return predicate();
}

PluginManager _mgrWithManifest() {
  final mgr = PluginManager();
  mgr.install(jsonEncode(<String, dynamic>{
    'id': 'com.forgeai.example',
    'name': 'Example',
    'version': '1.0.0',
    'api_version': 1,
    'entry': 'main.dart',
    'min_host_version': '0.1.0',
    'description': 'tool e2e',
    'permissions': <String>[
      'filesystem:read',
      'filesystem:write',
      'model',
      'terminal',
      'notification',
    ],
  }));
  return mgr;
}

void main() {
  group('AgentToolRegistry', () {
    test('注册、生成 OpenAI 工具定义、按名执行、注销', () async {
      final reg = AgentToolRegistry(
        callTool: (pid, method, params) async {
          expect(pid, 'plug');
          expect(method, 'tool.invoke');
          return <String, dynamic>{
            'result': <String, dynamic>{'echoed': (params as Map)['name']},
          };
        },
      );
      reg.register(
        pluginId: 'plug',
        name: 'do.thing',
        description: '做点事',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'x': <String, dynamic>{'type': 'string'}
          },
        },
      );
      expect(reg.count, 1);
      final openai = reg.toOpenAITools().single;
      expect(openai['type'], 'function');
      expect((openai['function'] as Map)['name'], 'do_thing');
      expect(reg.resolveName('do_thing'), 'do.thing');
      expect(reg.resolveName('do.thing'), 'do.thing');

      final r = await reg
          .invoke(const ToolCall('c1', 'do.thing', <String, dynamic>{}));
      expect(r.ok, isTrue);
      expect((r.value as Map)['echoed'], 'do.thing');

      expect(reg.unregister('plug', 'do.thing'), 1);
      expect(reg.count, 0);
      final missing = await reg
          .invoke(const ToolCall('c2', 'do.thing', <String, dynamic>{}));
      expect(missing.ok, isFalse);
    });

    test('未授权权限的工具无法注册', () {
      final reg = AgentToolRegistry(
        hasPermission: (pid, perm) => perm == 'notification',
      );
      expect(
        () => reg.register(
          pluginId: 'plug',
          name: 'needs.fs',
          description: '需要文件权限',
          requiredPermission: 'filesystem:read',
        ),
        throwsStateError,
      );
      reg.register(
        pluginId: 'plug',
        name: 'notify',
        description: '通知',
        requiredPermission: 'notification',
      );
      expect(reg.count, 1);
    });

    test('文本协议解析工具调用指令', () {
      final text = '我先算一下。\n'
          '<<<TOOL:{"name":"text.stats","arguments":{"text":"hi there"}}>>>\n'
          '<<<TOOL:{"name":"fs.peek","arguments":{"path":"a.txt"}}>>>';
      final calls = AgentToolRegistry.parseTextToolCalls(text);
      expect(calls.length, 2);
      expect(calls[0].name, 'text.stats');
      expect((calls[0].arguments)['text'], 'hi there');
      expect(calls[1].name, 'fs.peek');
    });
  });

  group('ModelClient function calling（本地 mock 端点）', () {
    test('解析 tool_calls 并保留文本', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((HttpRequest req) async {
        await req.drain<void>();
        resJson(
          req.response,
          <String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': '我来调用工具',
                  'tool_calls': <dynamic>[
                    <String, dynamic>{
                      'id': 'call_1',
                      'type': 'function',
                      'function': <String, dynamic>{
                        'name': 'text.stats',
                        'arguments': '{"text":"a b c"}',
                      },
                    },
                  ],
                },
              },
            ],
          },
        );
      });

      final models = ModelManager(
          secrets: SecretStoreRef(InMemorySecretStore(machineSeed: 'k')));
      await models.configure(
        id: 'mock',
        baseUrl: 'http://${server.address.host}:${server.port}',
        modelId: 'mock-model',
        apiKey: 'sk-test',
      );
      final result = await models.completeWithTools(
        'mock',
        '统计文本',
        tools: <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'function',
            'function': <String, dynamic>{'name': 'text.stats'},
          },
        ],
      );
      expect(result.text, '我来调用工具');
      expect(result.hasTools, isTrue);
      expect(result.toolCalls.single.name, 'text.stats');
      expect((result.toolCalls.single.arguments)['text'], 'a b c');
    });
  });

  group('端到端：真实插件注册工具并被 Agent 调用', () {
    test('插件注册 text.stats/fs.peek，registry 真实执行；SubAgent 回路回灌结果', () async {
      final dir = await Directory.systemTemp.createTemp('forgeai_tool_e2e_');
      addTearDown(() => dir.delete(recursive: true));

      // 准备一个带内容的文件供 fs.peek 读取。
      File('${dir.path}/sample.txt')
          .writeAsStringSync('line one\nline two\nline three');

      final logger = Logger();
      final policy = PermissionPolicy(confirm: (path, op) => true)
        ..grant(Permission.read)
        ..grant(Permission.write);
      final project = Project(id: 'p', name: 'P', rootPath: dir.path);
      final workspace =
          Workspace(project: project, policy: policy, logger: logger);
      final models = ModelManager();
      final mgr = _mgrWithManifest();

      // 工具注册中心：callTool 指向 runner（延迟引用，运行时已赋值）。
      late final PluginRunner runner;
      final reg = AgentToolRegistry(
        callTool: (pid, method, params) async {
          final RpcMessage resp = await runner.call(pid, method, params);
          if (resp.type == RpcMessageType.error) {
            return <String, dynamic>{'error': resp.error};
          }
          // 与生产 WebServer 一致：原始返回交给 registry 统一解包。
          return resp.result;
        },
        hasPermission: (pid, perm) => mgr.hasPermission(pid, perm),
      );

      final host = PluginHost(
        manager: mgr,
        models: models,
        logger: logger,
        workspaceFor: () => workspace,
        toolRegistry: reg,
      );
      runner = PluginRunner(
        manager: mgr,
        logger: logger,
        pluginRoot: '$_repoRoot/plugins/example-plugin',
        host: host,
      );

      final result = await runner.load(
          'com.forgeai.example', '$_repoRoot/plugins/example-plugin/main.dart');
      expect(result.ok, isTrue, reason: '插件加载失败: ${result.error}');

      // 等待插件把两个工具注册完。
      final registered = await _waitFor(() => reg.count >= 2);
      expect(registered, isTrue, reason: '插件未注册工具，实际 ${reg.count} 个');
      expect(reg.get('text.stats'), isNotNull);
      expect(reg.get('fs.peek'), isNotNull);

      // 直接通过 registry 调用纯本地工具。
      final stats = await reg.invoke(const ToolCall('c1', 'text.stats',
          <String, dynamic>{'text': 'hello big world\nsecond line'}));
      expect(stats.ok, isTrue, reason: 'text.stats 执行失败: ${stats.error}');
      final statsMap = stats.value as Map;
      expect(statsMap['lines'], 2);
      expect(statsMap['words'], 5);

      // 调用需要宿主文件能力的工具（走插件 -> 宿主 fs.read）。
      final peek = await reg.invoke(const ToolCall('c2', 'fs.peek',
          <String, dynamic>{'path': 'sample.txt', 'max_chars': 20}));
      expect(peek.ok, isTrue, reason: 'fs.peek 执行失败: ${peek.error}');
      expect((peek.value as Map)['content'],
          'line one\nline two\nline three'.substring(0, 20));

      // ---- SubAgent 完整工具回路（mock 模型：首轮 tool_calls，次轮最终文本）----
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      int callNo = 0;
      server.listen((HttpRequest req) async {
        await req.drain<void>();
        callNo++;
        if (callNo == 1) {
          resJson(req.response, <String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': '',
                  'tool_calls': <dynamic>[
                    <String, dynamic>{
                      'id': 'call_stats',
                      'type': 'function',
                      'function': <String, dynamic>{
                        'name': 'text.stats',
                        'arguments': '{"text":"one two three"}',
                      },
                    },
                  ],
                },
              },
            ],
          });
        } else {
          resJson(req.response, <String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': '统计完成：共 3 个词。',
                },
              },
            ],
          });
        }
      });
      await models.configure(
        id: 'loop',
        baseUrl: 'http://${server.address.host}:${server.port}',
        modelId: 'mock-model',
        apiKey: 'sk-test',
      );

      final bus = MessageBus();
      final agent = SubAgent(
        id: 'sub-code',
        role: 'code',
        description: 'code',
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: 'loop',
        toolRegistry: reg,
      );
      final agentResult = await agent.execute(AgentTask(
        id: 't1',
        title: '统计',
        description: '统计 one two three 的词数',
        role: 'code',
      ));
      expect(agentResult.ok, isTrue,
          reason: 'Agent 工具回路失败: ${agentResult.error}');
      expect(agentResult.output['model_output'], contains('3 个词'));
      final toolTrace =
          (agentResult.output['tool_output'] as Map)['tools_used'] as List;
      expect(toolTrace.isNotEmpty, isTrue);
      expect((toolTrace.first as Map)['name'], 'text.stats');
      expect(callNo, 2, reason: '应有两轮模型调用（工具调用 + 回灌总结）');

      await runner.unload('com.forgeai.example');
    });
  });
}

void resJson(HttpResponse res, Object body) {
  res.headers.contentType = ContentType.json;
  res.write(jsonEncode(body));
  res.close();
}
