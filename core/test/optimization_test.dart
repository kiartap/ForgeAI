/// 持久化 / 上下文裁剪 / 计划校验 / 提示词钩子轨迹 测试。

library;

import 'dart:convert';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  group('动态子 Agent 持久化与复制', () {
    test('toStorageJson / fromStorageJson 完整恢复定义、继承、总结与上下文', () {
      final MessageBus bus = MessageBus();
      final ModelManager models = ModelManager();
      final Logger logger = Logger();
      final ChatMessage toolCallMsg = const ChatMessage(
        'assistant',
        '',
        toolCalls: <ToolCall>[
          ToolCall('call-1', 'fs.write', <String, dynamic>{'path': 'a.txt', 'content': 'hi'}),
        ],
      );
      final SubAgent a = SubAgent(
        id: 'sub-api',
        role: 'code',
        description: 'API 专长',
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: 'default',
        customPrompt: '禁止改动数据库迁移',
        inheritFrom: 'sub-code',
        inheritMode: 'summary',
        inheritedSummary: '旧总结内容',
        selfSummary: '自己的总结',
        contextHistory: <ChatMessage>[
          const ChatMessage('user', '改 a 文件'),
          toolCallMsg,
          ChatMessage.toolResult('call-1', '{"ok":true}'),
          const ChatMessage('assistant', '已完成'),
        ],
      );
      final Map<String, dynamic> json = a.toStorageJson();
      final SubAgent? restored = SubAgent.fromStorageJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(json)) as Map),
        bus: bus,
        models: models,
        logger: logger,
      );
      expect(restored, isNotNull);
      expect(restored!.id, 'sub-api');
      expect(restored.description, 'API 专长');
      expect(restored.customPrompt, '禁止改动数据库迁移');
      expect(restored.inheritFrom, 'sub-code');
      expect(restored.inheritMode, 'summary');
      expect(restored.inheritedSummary, '旧总结内容');
      expect(restored.selfSummary, '自己的总结');
      expect(restored.contextHistory.length, 4);
      expect(restored.contextHistory[1].toolCalls!.single.name, 'fs.write');
      expect(restored.contextHistory[1].toolCalls!.single.arguments['path'], 'a.txt');
      expect(restored.contextHistory[2].toolCallId, 'call-1');

      // 关闭完整上下文时只保存定义与总结。
      final Map<String, dynamic> slim = a.toStorageJson(includeContext: false);
      expect(slim.containsKey('context_history'), isFalse);
      final SubAgent? slimRestored = SubAgent.fromStorageJson(
        slim,
        bus: bus,
        models: models,
        logger: logger,
      );
      expect(slimRestored!.contextHistory, isEmpty);
      expect(slimRestored.selfSummary, '自己的总结');
    });

    test('copyWith 保留上下文与总结，只更新职责描述与额外提示词', () {
      final SubAgent a = SubAgent(
        id: 'sub-x',
        role: 'review',
        description: '旧描述',
        bus: MessageBus(),
        models: ModelManager(),
        logger: Logger(),
        customPrompt: '旧提示词',
        contextHistory: const <ChatMessage>[ChatMessage('user', '历史')],
        selfSummary: '总结',
      );
      final SubAgent b = a.copyWith(description: '新描述', customPrompt: '新提示词');
      expect(b.description, '新描述');
      expect(b.customPrompt, '新提示词');
      expect(b.contextHistory.single.content, '历史');
      expect(b.selfSummary, '总结');
      expect(b.id, 'sub-x');
    });

    test('ModelConfig 持久化 contextWindow', () {
      const ModelConfig cfg = ModelConfig(
        id: 'default',
        name: 'm',
        baseUrl: 'http://x',
        apiKeyRef: 'k',
        modelId: 'mid',
        contextWindow: 64000,
      );
      final ModelConfig back = ModelConfig.fromJson(cfg.toJson());
      expect(back.contextWindow, 64000);
    });
  });

  group('按 token 预算裁剪上下文', () {
    test('丢弃最早的整轮，并保证 assistant tool_calls 与 tool 结果成对', () {
      final List<ChatMessage> history = <ChatMessage>[
        ChatMessage('user', '旧任务'.padRight(400, 'x')),
        const ChatMessage('assistant', '', toolCalls: <ToolCall>[
          ToolCall('c1', 'fs.read', <String, dynamic>{'path': 'big.dart'}),
        ]),
        ChatMessage.toolResult('c1', 'R' * 2000),
        const ChatMessage('assistant', '旧回答'),
        const ChatMessage('user', '新任务'),
        const ChatMessage('assistant', '新回答'),
      ];
      final List<ChatMessage> trimmed =
          SubAgent.trimMessages(history, maxTokens: 120);
      expect(trimmed.first.role, 'user');
      expect(trimmed.first.content, '新任务');
      expect(trimmed.any((ChatMessage m) => m.toolCallId == 'c1'), isFalse);
      // 留下的 turn 中不存在孤立 tool 消息。
      for (final ChatMessage m in trimmed) {
        if (m.role == 'tool') {
          expect(trimmed.any((ChatMessage x) => x.toolCalls?.any((ToolCall c) => c.id == m.toolCallId) == true), isTrue);
        }
      }
    });

    test('单轮超预算时截短超长的非 user 内容，保留任务目标', () {
      final List<ChatMessage> history = <ChatMessage>[
        const ChatMessage('user', '分析这个大文件'),
        ChatMessage.toolResult('c1', 'A' * 40000),
        const ChatMessage('assistant', '结论'),
      ];
      final List<ChatMessage> trimmed =
          SubAgent.trimMessages(history, maxTokens: 300);
      expect(trimmed.first.content, '分析这个大文件');
      final ChatMessage toolMsg =
          trimmed.firstWhere((ChatMessage m) => m.role == 'tool');
      expect(toolMsg.toolCallId, 'c1');
      expect(toolMsg.content.length, lessThan(40000));
    });
  });

  group('计划校验与修复', () {
    MasterAgent makeMaster() => MasterAgent(
          id: 'master',
          bus: MessageBus(),
          models: ModelManager(),
          queue: TaskQueue(),
          logger: Logger(),
        );

    test('修复非法 role、越界/自依赖、环依赖与未知 agent_id', () {
      final MasterAgent master = makeMaster();
      master.registerSubAgent(SubAgent(
        id: 'sub-api',
        role: 'code',
        description: 'API',
        bus: MessageBus(),
        models: ModelManager(),
        logger: Logger(),
      ));
      final String raw = jsonEncode(<String, dynamic>{
        'tasks': <dynamic>[
          <String, dynamic>{
            'title': 'A',
            'description': '任务 A',
            'role': 'hacker',
            'agent_id': 'sub-missing',
            'depends_on': <dynamic>[1, 99],
          },
          <String, dynamic>{
            'title': 'B',
            'description': '',
            'role': 'test',
            'depends_on': <dynamic>[0, 0],
          },
        ],
      });
      final PlanValidationResult res =
          master.validatePlanText(raw, fallbackRequirement: '需求', validateAgents: true);
      expect(res.ok, isFalse);
      expect(res.issues, isNotEmpty);
      expect(res.plan.tasks.length, 2);
      expect(res.plan.tasks[0].role, 'code');
      expect(res.plan.tasks[0].agentId, isNull);
      expect(res.plan.tasks[0].dependsOn.contains(99), isFalse);
      expect(res.plan.tasks[1].description, 'B');
      // 环依赖被打破：两条边不会同时保留。
      final bool aDepB = res.plan.tasks[0].dependsOn.contains(1);
      final bool bDepA = res.plan.tasks[1].dependsOn.contains(0);
      expect(aDepB && bDepA, isFalse);
    });

    test('空计划 / 无法解析时退化为单个 code 任务', () {
      final MasterAgent master = makeMaster();
      final PlanValidationResult empty =
          master.validatePlanText('{"tasks":[]}', fallbackRequirement: '实现登录');
      expect(empty.plan.tasks.single.role, 'code');
      expect(empty.plan.tasks.single.description, '实现登录');
      expect(empty.issues, isNotEmpty);

      final PlanValidationResult garbage =
          master.validatePlanText('not json', fallbackRequirement: '修复 bug');
      expect(garbage.plan.tasks.single.description, '修复 bug');
    });

    test('合法的计划与正确的 agent_id 原样保留', () {
      final MasterAgent master = makeMaster();
      master.registerSubAgent(SubAgent(
        id: 'sub-api',
        role: 'code',
        description: 'API',
        bus: MessageBus(),
        models: ModelManager(),
        logger: Logger(),
      ));
      final PlanValidationResult res = master.validatePlanText(
        jsonEncode(<String, dynamic>{
          'tasks': <dynamic>[
            <String, dynamic>{
              'title': '检索',
              'description': '检索 API 文件',
              'role': 'search',
              'depends_on': <dynamic>[],
            },
            <String, dynamic>{
              'title': '修改',
              'description': '修改 api.dart',
              'role': 'code',
              'agent_id': 'sub-api',
              'depends_on': <dynamic>[0],
            },
          ],
        }),
        fallbackRequirement: '需求',
        validateAgents: true,
      );
      expect(res.ok, isTrue);
      expect(res.plan.tasks[1].agentId, 'sub-api');
      expect(res.plan.tasks[1].dependsOn, <int>[0]);
    });
  });

  group('提示词钩子执行轨迹', () {
    test('记录阶段/钩子/优先级/动作/长度/预览，并支持清空与条数限制', () async {
      final Set<String> granted = <String>{'com.a'};
      final PromptHookRegistry hooks = PromptHookRegistry(
        hasPermission: (String pid, String perm) => granted.contains(pid),
        callPlugin: (String pid, String method, Object? params) async {
          return <String, dynamic>{'append': 'APPENDED'};
        },
      );
      hooks.register(pluginId: 'com.a', name: 'h1', stage: 'system', priority: 5);
      final String out = await hooks.apply('system', 'BASE');
      expect(out, 'BASE\n\nAPPENDED');
      final List<Map<String, dynamic>> traces = hooks.tracesToJson();
      expect(traces.length, 1);
      expect(traces.first['stage'], 'system');
      expect(traces.first['plugin_id'], 'com.a');
      expect(traces.first['hook'], 'h1');
      expect(traces.first['priority'], 5);
      expect(traces.first['action'], 'append');
      expect(traces.first['changed'], isTrue);
      expect(traces.first['preview'], contains('APPENDED'));

      // 权限收回后记录 skip 轨迹。
      granted.clear();
      await hooks.apply('system', 'BASE');
      final List<Map<String, dynamic>> afterSkip = hooks.tracesToJson();
      expect(afterSkip.first['action'], 'skip');
      expect(afterSkip.first['reason'], 'permission');
      expect(hooks.tracesToJson(limit: 1).length, 1);

      hooks.clearTraces();
      expect(hooks.tracesToJson(), isEmpty);
    });
  });
}
