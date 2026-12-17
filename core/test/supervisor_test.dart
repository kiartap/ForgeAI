import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 假上游：能同时当 planner、子 Agent 与值守模型用。
///
/// - `stream: true` → 子 Agent 的工具循环，回一段没 tool_calls 的普通回答；
/// - system 里含「主控经理」→ 值守巡检，回我们指定的决策 JSON；
/// - system 里含「主控规划」→ planner，回 2 个并行任务；
/// - 其余 → 普通补全。
class _FakeUpstream {
  final HttpServer server;
  int active = 0;
  int peak = 0;
  int plannerCalls = 0;
  int supervisorCalls = 0;
  int agentCalls = 0;
  Map<String, dynamic> decision = <String, dynamic>{'action': 'continue'};
  Map<String, dynamic> plan = <String, dynamic>{
    'tasks': <Map<String, dynamic>>[
      <String, dynamic>{'title': '模块 A', 'description': '改 A', 'role': 'code'},
      <String, dynamic>{'title': '模块 B', 'description': '改 B', 'role': 'code'},
    ],
  };

  _FakeUpstream._(this.server);

  static Future<_FakeUpstream> start({int delayMs = 250}) async {
    final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final _FakeUpstream up = _FakeUpstream._(server);
    server.listen((HttpRequest req) async {
      final String body = await utf8.decoder.bind(req).join();
      Map<String, dynamic> decoded = <String, dynamic>{};
      try {
        decoded = jsonDecode(body) as Map<String, dynamic>;
      } catch (_) {}
      final String sys = jsonEncode(decoded['messages'] ?? '');
      final bool stream = decoded['stream'] == true;

      up.active += 1;
      if (up.active > up.peak) up.peak = up.active;
      try {
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        if (stream) {
          up.agentCalls += 1;
          req.response.headers.contentType =
              ContentType('text', 'event-stream', charset: 'utf-8');
          req.response.write(
              'data: {"choices":[{"delta":{"content":"已完成。"}}]}\n\n');
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
          return;
        }
        String content;
        if (sys.contains('主控经理')) {
          up.supervisorCalls += 1;
          content = jsonEncode(up.decision);
        } else if (sys.contains('主控规划')) {
          up.plannerCalls += 1;
          content = jsonEncode(up.plan);
        } else {
          content = '好的';
        }
        req.response.headers.contentType =
            ContentType('application', 'json', charset: 'utf-8');
        req.response.write(jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': content
              },
              'finish_reason': 'stop',
            },
          ],
        }));
        await req.response.close();
      } finally {
        up.active -= 1;
      }
    });
    return up;
  }

  Future<void> close() => server.close(force: true);
}

Future<MasterAgent> _master(_FakeUpstream up,
    {SupervisorConfig? supervisor}) async {
  final SecretStore secrets =
      InMemorySecretStore(machineSeed: 'seedseedseedseed');
  await secrets.setEncrypted('k', 'sk-test');
  final ModelManager models = ModelManager(secrets: SecretStoreRef(secrets));
  await models.configure(
    id: 'mock',
    baseUrl: 'http://127.0.0.1:${up.server.port}/v1',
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
  master.supervisor = supervisor ?? SupervisorConfig();
  master.registerSubAgent(SubAgent(
    id: 'sub-code',
    role: 'code',
    description: '写代码',
    bus: bus,
    models: models,
    logger: Logger(),
    modelConfigId: 'mock',
  ));
  return master;
}

/// 从消息历史里捞出主控广播的「这次开不开值守」。
String _superviseMode(MasterAgent master) {
  for (final AgentMessage m in master.bus.history.reversed) {
    final Object? a = m.payload['activity'];
    if (a is Map && a['trigger'] == 'mode') {
      return '${a['action']}';
    }
  }
  return '';
}

const String _longRequirement =
    '帮我看看这个项目里的两个模块，分别整理出它们各自的职责与调用关系，写成两份说明文档';


void main() {
  group('多 Agent 调度', () {
    test('SupervisorConfig 默认值：并发 5、各项上限 3', () {
      final SupervisorConfig c = SupervisorConfig();
      expect(c.concurrency, 5);
      expect(c.maxReviews, 3);
      expect(c.maxSelfAssign, 3);
      expect(c.maxSpawnAgents, 3);
      expect(c.maxDepth, 3);
      expect(c.enabled, isTrue);
      final SupervisorConfig back =
          SupervisorConfig.fromJson(c.toJson());
      expect(back.concurrency, 5);
      expect(back.maxDepth, 3);
    });

    test('readyBatch 只放行依赖已完成的任务', () {
      final TaskQueue q = TaskQueue();
      q.add(Task(id: 'a', title: 'A', description: 'a'));
      q.add(Task(id: 'b', title: 'B', description: 'b'));
      q.add(Task(
          id: 'c', title: 'C', description: 'c', dependsOn: <String>['a']));
      expect(q.readyBatch(limit: 5).map((Task t) => t.id), <String>['a', 'b']);
      q.get('a')!.complete('ok');
      expect(q.readyBatch(limit: 5).map((Task t) => t.id), <String>['b', 'c']);
    });

    test('同层任务真的并发跑（同时在途 ≥ 2）', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 300);
      try {
        final MasterAgent master = await _master(up,
            supervisor: SupervisorConfig(concurrency: 3, maxReviews: 0));
        master.enqueuePlan(Plan(<PlanItem>[
          const PlanItem(title: 'A', description: '改 A', role: 'code'),
          const PlanItem(title: 'B', description: '改 B', role: 'code'),
          const PlanItem(title: 'C', description: '改 C', role: 'code'),
        ]));
        await master.runQueue();
        expect(up.peak >= 2, isTrue,
            reason: '峰值同时在途只有 ${up.peak}，说明还是串行派发');
      } finally {
        await up.close();
      }
    });

    test('计划全跑完会拉起经理巡检一次', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 80);
      up.decision = <String, dynamic>{'action': 'finish', 'reason': '都做完了'};
      try {
        final MasterAgent master = await _master(up,
            supervisor: SupervisorConfig(concurrency: 2, maxReviews: 2));
        master.enqueuePlan(Plan(<PlanItem>[
          const PlanItem(title: 'A', description: '改 A', role: 'code'),
          const PlanItem(title: 'B', description: '改 B', role: 'code'),
        ]));
        await master.runQueue();
        expect(up.supervisorCalls >= 1, isTrue,
            reason: '任务都完成后没有唤起经理验收');
      } finally {
        await up.close();
      }
    });

    test('经理自己加活受上限约束', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 60);
      up.decision = <String, dynamic>{
        'action': 'assign',
        'reason': '补一个测试',
        'tasks': <Map<String, dynamic>>[
          <String, dynamic>{
            'title': '补测试',
            'description': '补一个测试',
            'role': 'test'
          },
          <String, dynamic>{
            'title': '补文档',
            'description': '补一个文档',
            'role': 'code'
          },
        ],
      };
      try {
        final MasterAgent master = await _master(
          up,
          supervisor: SupervisorConfig(
              concurrency: 2, maxReviews: 1, maxSelfAssign: 1),
        );
        master.enqueuePlan(Plan(<PlanItem>[
          const PlanItem(title: 'A', description: '改 A', role: 'code'),
          const PlanItem(title: 'B', description: '改 B', role: 'code'),
        ]));
        await master.runQueue();
        final List<Task> extra = master.queue.tasks
            .where((Task t) => t.id.startsWith('extra-'))
            .toList();
        expect(extra, hasLength(1), reason: 'maxSelfAssign=1 只应追加一个任务');
      } finally {
        await up.close();
      }
    });

    test('mode 默认自动，老配置 enabled=false 迁移成 off', () {
      expect(SupervisorConfig().mode, 'auto');
      expect(SupervisorConfig().allows, isTrue);
      expect(SupervisorConfig(mode: 'off').allows, isFalse);
      final SupervisorConfig legacy = SupervisorConfig.fromJson(
          <String, dynamic>{'enabled': false});
      expect(legacy.mode, 'off');
      expect(legacy.allows, isFalse);
      expect(SupervisorConfig.fromJson(<String, dynamic>{'mode': 'on'}).mode,
          'on');
    });

    test('用户说“不用巡检”，多任务也不值守', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 10);
      try {
        final MasterAgent master = await _master(up);
        await master.execute(AgentTask(
            id: 'm1',
            title: '整理模块',
            description: '$_longRequirement，不用巡检，直接给结果就行',
            role: 'code'));
        expect(_superviseMode(master), 'supervise-off');
      } finally {
        await up.close();
      }
    });

    test('用户说“直到完成”，单任务也值守', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 10);
      up.plan = <String, dynamic>{
        'supervise': false,
        'tasks': <Map<String, dynamic>>[
          <String, dynamic>{'title': '写文档', 'description': '写一份文档', 'role': 'code'},
        ],
      };
      try {
        final MasterAgent master = await _master(up);
        await master.execute(AgentTask(
            id: 'm1',
            title: '写文档',
            description: '$_longRequirement，直到完成再停',
            role: 'code'));
        expect(_superviseMode(master), 'supervise-on',
            reason: '用户明确要求盯到完成，不该被模型或单任务规则压掉');
      } finally {
        await up.close();
      }
    });

    test('模型自己给 supervise=true 就值守，给 false 就不值守', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 10);
      try {
        up.plan = <String, dynamic>{
          'supervise': true,
          'tasks': <Map<String, dynamic>>[
            <String, dynamic>{'title': 'A', 'description': '干 A', 'role': 'code'},
          ],
        };
        MasterAgent m1 = await _master(up);
        await m1.execute(AgentTask(
            id: 'm1', title: 'A', description: _longRequirement, role: 'code'));
        expect(_superviseMode(m1), 'supervise-on');

        up.plan = <String, dynamic>{
          'supervise': false,
          'tasks': <Map<String, dynamic>>[
            <String, dynamic>{'title': 'A', 'description': '干 A', 'role': 'code'},
            <String, dynamic>{'title': 'B', 'description': '干 B', 'role': 'code'},
          ],
        };
        final MasterAgent m2 = await _master(up);
        await m2.execute(AgentTask(
            id: 'm2', title: 'AB', description: _longRequirement, role: 'code'));
        expect(_superviseMode(m2), 'supervise-off',
            reason: '模型判断不用值守时应尊重它，即使有两个任务');
      } finally {
        await up.close();
      }
    });

    test('派生层级到顶就派不下去', () async {
      final _FakeUpstream up = await _FakeUpstream.start(delayMs: 10);
      try {
        final MasterAgent master = await _master(up,
            supervisor: SupervisorConfig(maxDepth: 1));
        final SubAgent child = master.subAgents.first;
        expect(child.depth, 1);
        expect(child.delegateTo, isNotNull);
        Object? err;
        try {
          await child.delegateTo!(<Map<String, dynamic>>[
            <String, dynamic>{'description': '再派一层'}
          ]);
        } catch (e) {
          err = e;
        }
        expect(err, isNotNull, reason: 'maxDepth=1 时子 Agent 不该还能派活');
      } finally {
        await up.close();
      }
    });
  });
}
