import 'dart:convert';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  group('JsonRpc', () {
    test('request roundtrip', () {
      final req = JsonRpc.request(1, 'tool.call', {'name': 'read_file'});
      final parsed = JsonRpc.parse(jsonEncode(req));
      expect(parsed.type, RpcMessageType.request);
      expect(parsed.id, 1);
      expect(parsed.method, 'tool.call');
      expect((parsed.params as Map)['name'], 'read_file');
    });

    test('response and error parse', () {
      final resp = JsonRpc.parse(jsonEncode(JsonRpc.response(2, 'ok')));
      expect(resp.type, RpcMessageType.result);
      expect(resp.result, 'ok');

      final err = JsonRpc.parse(jsonEncode(JsonRpc.errorResponse(3, -32000, 'boom')));
      expect(err.type, RpcMessageType.error);
      expect((err.error as Map)['message'], 'boom');
    });

    test('notification has no id', () {
      final parsed = JsonRpc.parse(jsonEncode(JsonRpc.notification('status', {'a': 1})));
      expect(parsed.type, RpcMessageType.notification);
      expect(parsed.id, isNull);
    });

    test('invalid json -> parseError', () {
      final parsed = JsonRpc.parse('not json');
      expect(parsed.type, RpcMessageType.parseError);
    });
  });

  group('AgentMessage schema', () {
    test('json roundtrip preserves all fields', () {
      final msg = AgentMessage(
        taskId: 't1',
        parentTaskId: 'root',
        agentId: 'code-1',
        type: MessageType.result,
        state: TaskState.done,
        payload: {'artifacts': ['a.dart']},
        trace: TaskTrace(elapsed: const Duration(milliseconds: 12), model: 'gpt-4', retries: 1),
      );
      final decoded = AgentMessage.fromJson(msg.toJson());
      expect(decoded.taskId, 't1');
      expect(decoded.parentTaskId, 'root');
      expect(decoded.agentId, 'code-1');
      expect(decoded.type, MessageType.result);
      expect(decoded.state, TaskState.done);
      expect(decoded.trace.retries, 1);
      expect(decoded.trace.model, 'gpt-4');
      expect(decoded.trace.elapsed?.inMilliseconds, 12);
    });
  });

  group('MessageBus', () {
    test('publish delivers to subscriber and history', () async {
      final bus = MessageBus();
      final received = <AgentMessage>[];
      final sub = bus.subscribe('agent-x').listen(received.add);
      final msg = AgentMessage(
          taskId: 't', agentId: 'm', type: MessageType.dispatch, state: TaskState.running);
      bus.publish('agent-x', msg);
      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));
      expect(bus.history, hasLength(1));
      await sub.cancel();
      await bus.dispose();
    });
  });

  group('TaskQueue', () {
    test('dependency ordering', () {
      final queue = TaskQueue();
      final a = Task(id: 'a', title: 'A', description: '');
      final b = Task(id: 'b', title: 'B', description: '', dependsOn: const ['a']);
      final c = Task(id: 'c', title: 'C', description: '', dependsOn: const ['a']);
      queue.addAll([b, c, a]);

      final order = <String>[];
      Task? t;
      while ((t = queue.next()) != null) {
        order.add(t.id);
        t.complete();
        queue.complete(t);
      }
      expect(order, ['a', 'b', 'c']);
      expect(queue.allDone, isTrue);
    });

    test('cancel fails the future', () async {
      final t = Task(id: 'x', title: 'X', description: '');
      t.cancel();
      await expectLater(t.done, throwsA(isA<TaskCancelledException>()));
      expect(t.state, TaskState.cancelled);
    });
  });

  group('PermissionPolicy', () {
    test('denies ungranted permission', () {
      final policy = PermissionPolicy();
      final tool = ReadOnlyStub();
      final result = policy.check(tool, {});
      expect(result, isNotNull);
      expect(result!.ok, isFalse);
      expect(result.error, contains('permission_denied'));
    });

    test('allows granted, risky requires confirm', () {
      var confirmed = false;
      final policy = PermissionPolicy(confirm: (path, op) {
        confirmed = true;
        return true;
      });
      policy.grant(Permission.write);
      final tool = RiskyWriteStub();
      expect(policy.check(tool, {'path': '/tmp/x'}), isNull);
      expect(confirmed, isTrue);
    });
  });

  group('SecretStore', () {
    test('encrypts and decrypts with machine seed', () async {
      final store = SecretStore(machineSeed: 'machine-123');
      var saved = '';
      final s = _MemorySecretStore('machine-123')
        ..onSave = (k, v) => saved = v;
      await s.set('api_key', 'sk-test-12345');
      expect(saved, isNot(contains('sk-test-12345')));
      expect(await s.get('api_key'), 'sk-test-12345');
    });
  });

  group('PluginManifest', () {
    test('parse and validate required fields', () {
      final manifest = PluginManifest.parse(jsonEncode({
        'id': 'com.example.hello',
        'name': 'Hello Plugin',
        'version': '1.0.0',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1.0',
        'permissions': ['network'],
      }));
      expect(manifest.id, 'com.example.hello');
      expect(manifest.permissions, [Permission.network]);
    });

    test('missing field throws', () {
      expect(
        () => PluginManifest.parse(jsonEncode({'id': 'x'})),
        throwsFormatException,
      );
    });
  });

  group('PluginBridge', () {
    test('dispatch request to handler and return JSON-RPC response', () async {
      final bridge = PluginBridge();
      bridge.registerHandler('echo', (params) async => params);
      final out = await bridge.handle(jsonEncode(JsonRpc.request(1, 'echo', {'x': 1})));
      expect(out, isNotNull);
      final parsed = JsonRpc.parse(out!);
      expect(parsed.type, RpcMessageType.result);
      expect((parsed.result as Map)['x'], 1);
    });

    test('unknown method -> -32601', () async {
      final bridge = PluginBridge();
      final out = await bridge.handle(jsonEncode(JsonRpc.request(1, 'nope')));
      final parsed = JsonRpc.parse(out!);
      expect(parsed.type, RpcMessageType.error);
      expect((parsed.error as Map)['code'], -32601);
    });
  });

  group('MasterAgent.parsePlan', () {
    test('parses model JSON output', () {
      final agent = _TestMasterAgent();
      final plan = agent.parsePlan('''
Here is the plan:
{"tasks":[{"title":"write file","description":"create main.dart","role":"code","depends_on":[]},{"title":"run test","description":"dart test","role":"test","depends_on":[0]}]}
''');
      expect(plan.tasks, hasLength(2));
      expect(plan.tasks[1].role, 'test');
      expect(plan.tasks[1].dependsOn, [0]);
    });

    test('falls back to single task on garbage', () {
      final agent = _TestMasterAgent();
      final plan = agent.parsePlan('sorry I cannot help');
      expect(plan.tasks, hasLength(1));
      expect(plan.tasks.first.role, 'code');
    });
  });
}

class _TestMasterAgent extends MasterAgent {
  _TestMasterAgent()
      : super(
          id: 'master',
          bus: MessageBus(),
          models: ModelManager(),
          modelConfigId: 'unused',
          queue: TaskQueue(),
        );
}

class ReadOnlyStub implements Tool {
  @override
  ToolSpec get spec => const ToolSpec(
      name: 'stub', description: '', permission: Permission.read);

  @override
  Future<ToolResult> call(Map<String, Object?> args) async => const ToolResult.ok(null);
}

class RiskyWriteStub implements Tool {
  @override
  ToolSpec get spec => const ToolSpec(
      name: 'risky_write', description: '', permission: Permission.write, risky: true);

  @override
  Future<ToolResult> call(Map<String, Object?> args) async => const ToolResult.ok(null);
}

class _MemorySecretStore extends SecretStore {
  String? stored;
  void Function(String, String)? onSave;
  _MemorySecretStore(String seed) : super(machineSeed: seed);

  @override
  Future<void> saveKey(String key, String value) async {
    stored = value;
    onSave?.call(key, value);
  }

  @override
  Future<String?> loadKey(String key) async => stored;
}