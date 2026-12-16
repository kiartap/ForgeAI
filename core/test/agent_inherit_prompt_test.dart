/// 动态子 Agent 上下文继承 / 总结继承 + 插件提示词钩子 测试。

@Timeout(Duration(seconds: 120))
library;

import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

Future<bool> _waitFor(bool Function() predicate,
    {Duration timeout = const Duration(seconds: 60)}) async {
  final DateTime end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (predicate()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return predicate();
}

void main() {
  group('提示词钩子注册表', () {
    test('按 priority 排序，支持 append / prepend / 完整替换 / 权限校验', () async {
      final List<Map<String, dynamic>> calls = <Map<String, dynamic>>[];
      final Set<String> granted = <String>{'com.a'};
      final PromptHookRegistry hooks = PromptHookRegistry(
        hasPermission: (String pid, String perm) =>
            perm == 'prompt' && granted.contains(pid),
        callPlugin: (String pid, String method, Object? params) async {
          final Map<String, dynamic> p =
              Map<String, dynamic>.from(params as Map);
          calls.add(<String, dynamic>{'pid': pid, ...p});
          if (pid == 'com.a' && p['hook'] == 'a1')
            return <String, dynamic>{'append': 'A1'};
          if (pid == 'com.a' && p['hook'] == 'a2')
            return <String, dynamic>{'prepend': 'A2'};
          return <String, dynamic>{'prompt': 'REPLACED'};
        },
      );
      // 无权限插件注册应抛 StateError。
      expect(
          () => hooks.register(pluginId: 'com.b', name: 'b1', stage: 'system'),
          throwsStateError);
      // 非法 stage。
      expect(() => hooks.register(pluginId: 'com.a', name: 'x', stage: 'bad'),
          throwsArgumentError);

      hooks.register(
          pluginId: 'com.a', name: 'a2', stage: 'system', priority: 20);
      hooks.register(
          pluginId: 'com.a', name: 'a1', stage: 'system', priority: 10);
      hooks.register(pluginId: 'com.a', name: 'u1', stage: 'user', priority: 1);

      final String out = await hooks.apply('system', 'BASE',
          context: <String, dynamic>{'agent_id': 'sub-code'});
      expect(out, 'A2\n\nBASE\n\nA1');
      expect(calls.first['hook'], 'a1');
      expect(calls.first['prompt'], 'BASE');
      expect((calls.first['context'] as Map)['agent_id'], 'sub-code');

      // user 阶段只触发 u1；回调返回完整替换。
      final String userOut = await hooks.apply('user', 'U');
      expect(userOut, 'REPLACED');
      // plan 阶段无 hook。
      expect(await hooks.apply('plan', 'P'), 'P');

      // 权限收回后钩子自动跳过。
      granted.clear();
      expect(await hooks.apply('system', 'BASE'), 'BASE');
      expect(hooks.unregister('com.a'), 3);
      expect(hooks.all, isEmpty);
    });
  });

  group('子 Agent 上下文继承与总结', () {
    SubAgent make(String id, {String role = 'code'}) => SubAgent(
          id: id,
          role: role,
          description: '负责 $role 工作',
          bus: MessageBus(),
          models: ModelManager(),
          logger: Logger(),
        );

    test('完整上下文模式复制历史与总结；仅总结模式只带总结', () async {
      final SubAgent parent = make('sub-code');
      parent.contextHistory = <ChatMessage>[
        const ChatMessage('user', '任务A'),
        const ChatMessage('assistant', '已完成任务A，修改了 a.dart'),
      ];
      parent.selfSummary = '';
      final String summary = await parent.ensureSummary();
      expect(summary, contains('已完成任务A'));
      expect(parent.selfSummary, contains('已完成任务A'));

      final SubAgent full = make('sub-api');
      full.inheritFromParent(parent, mode: 'full');
      expect(full.inheritFrom, 'sub-code');
      expect(full.inheritMode, 'full');
      expect(full.contextHistory.length, 2);
      expect(full.inheritedSummary, contains('已完成任务A'));
      // 独立副本：修改子 Agent 历史不影响父 Agent。
      full.contextHistory.add(const ChatMessage('assistant', 'child'));
      expect(parent.contextHistory.length, 2);

      final SubAgent sum = make('sub-ui');
      sum.inheritFromParent(parent, mode: 'summary');
      expect(sum.inheritMode, 'summary');
      expect(sum.contextHistory, isEmpty);
      expect(sum.inheritedSummary, contains('已完成任务A'));
      expect(sum.inheritedSummary, isNot(contains('任务A\n')));
    });

    test('总结优先使用最近的工作记录，不被早期历史淹没', () async {
      final SubAgent a = make('sub-long');
      a.contextHistory = <ChatMessage>[
        for (int i = 0; i < 30; i++) ChatMessage('assistant', 'OLD_MARK_$i'),
        const ChatMessage('assistant', 'LATEST_MARK_完成最终任务'),
      ];
      final String s = await a.ensureSummary();
      expect(s, contains('LATEST_MARK_完成最终任务'));
      expect(s, contains('OLD_MARK_29'));
      expect(s, isNot(contains('OLD_MARK_0')));
    });

    test('主控计划支持 agent_id 指定专长子 Agent', () {
      final MasterAgent master = MasterAgent(
        id: 'master',
        bus: MessageBus(),
        models: ModelManager(),
        queue: TaskQueue(),
        logger: Logger(),
      );
      final Plan plan = master.parsePlan(jsonEncode(<String, dynamic>{
        'tasks': <dynamic>[
          <String, dynamic>{
            'title': '改 API',
            'description': '修改 api.dart',
            'role': 'code',
            'agent_id': 'sub-api',
            'depends_on': <int>[],
          }
        ]
      }));
      expect(plan.tasks.single.agentId, 'sub-api');
      expect(plan.toJson()['tasks'][0]['agent_id'], 'sub-api');
    });
  });

  group('插件提示词钩子真实进程 E2E', () {
    test('插件通过 prompt.register 钩子改写宿主的系统提示词', () async {
      final String repoRoot = Directory.current.parent.path;
      final PluginManager mgr = PluginManager();
      mgr.install(jsonEncode(<String, dynamic>{
        'id': 'com.forgeai.example',
        'name': 'Example Plugin',
        'version': '1.0.0',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1.0',
        'description': 'prompt hook e2e',
        'permissions': <String>['prompt', 'notification'],
      }));
      final Logger logger = Logger();
      late PluginRunner runner;
      final PromptHookRegistry hooks = PromptHookRegistry(
        callPlugin: (String pid, String method, Object? params) async {
          final RpcMessage reply = await runner.call(pid, method, params);
          if (reply.type == RpcMessageType.error) {
            throw StateError('plugin error: ${reply.error}');
          }
          return reply.result;
        },
        hasPermission: mgr.hasPermission,
        logger: logger,
      );
      final PluginHost host = PluginHost(
        manager: mgr,
        models: ModelManager(),
        logger: logger,
        workspaceFor: () => null,
        promptHooks: hooks,
      );
      runner = PluginRunner(
        manager: mgr,
        logger: logger,
        pluginRoot: '$repoRoot/plugins/example-plugin',
        host: host,
      );
      final PluginLoadResult loaded = await runner.load(
          'com.forgeai.example', '$repoRoot/plugins/example-plugin/main.dart',
          timeout: const Duration(seconds: 60));
      expect(loaded.ok, isTrue, reason: '${loaded.error}');
      final bool registered = await _waitFor(
          () => hooks.all.any((PromptHook h) => h.name == 'example-concise'));
      expect(registered, isTrue, reason: '插件未成功注册提示词钩子');
      final String out = await hooks.apply('system', 'BASE PROMPT',
          context: <String, dynamic>{'agent_id': 'sub-code', 'role': 'code'});
      expect(out, contains('BASE PROMPT'));
      expect(out, contains('example-plugin 提示词钩子'));
      await runner.unload('com.forgeai.example');
    });
  });
}
