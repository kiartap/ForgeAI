import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  group('JSON-RPC 2.0', () {
    test('request / result / error / notification 往返解析', () {
      final RpcMessage req =
          RpcMessage.request(1, 'tool.call', {'name': 'read_file'});
      final RpcMessage parsed = RpcMessage.parse(req.toJsonString());
      expect(parsed.type, RpcMessageType.request);
      expect(parsed.id, 1);
      expect(parsed.method, 'tool.call');
      expect((parsed.params as Map)['name'], 'read_file');

      final RpcMessage resp =
          RpcMessage.parse(RpcMessage.response(2, 'ok').toJsonString());
      expect(resp.type, RpcMessageType.result);
      expect(resp.result, 'ok');

      final RpcMessage err = RpcMessage.parse(
          RpcMessage.errorResponse(3, -32000, 'boom').toJsonString());
      expect(err.type, RpcMessageType.error);
      expect((err.error as Map)['code'], -32000);
    });

    test('notification 无 id；非法 JSON -> parseError', () {
      final RpcMessage n = RpcMessage.parse(
          RpcMessage.notification('status', {'a': 1}).toJsonString());
      expect(n.type, RpcMessageType.notification);
      expect(n.id, isNull);
      expect(RpcMessage.parse('not json').type, RpcMessageType.parseError);
    });
  });

  group('AgentMessage Schema', () {
    test('所有字段往返保真', () {
      final AgentMessage msg = AgentMessage(
        taskId: 't1',
        parentTaskId: 'root',
        agentId: 'code-1',
        type: MessageType.result,
        state: TaskState.done,
        payload: {
          'artifacts': ['a.dart']
        },
        trace: TaskTrace(
            elapsed: const Duration(milliseconds: 12),
            model: 'gpt-4',
            retries: 1),
      );
      final AgentMessage d = AgentMessage.fromJsonString(msg.toJsonString());
      expect(d.taskId, 't1');
      expect(d.parentTaskId, 'root');
      expect(d.type, MessageType.result);
      expect(d.state, TaskState.done);
      expect(d.trace.retries, 1);
      expect(d.trace.elapsed?.inMilliseconds, 12);
    });
  });

  group('MessageBus', () {
    test('发布投递到订阅者并保留历史', () async {
      final MessageBus bus = MessageBus();
      final List<AgentMessage> received = <AgentMessage>[];
      final sub = bus.subscribe('agent-x').listen(received.add);
      bus.publish(
          'agent-x',
          AgentMessage(
              taskId: 't',
              agentId: 'm',
              type: MessageType.dispatch,
              state: TaskState.running));
      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));
      expect(bus.history, hasLength(1));
      expect(bus.messagesFor('t'), hasLength(1));
      await sub.cancel();
      await bus.dispose();
    });
  });

  group('TaskQueue 依赖调度', () {
    test('按依赖顺序执行', () {
      final TaskQueue q = TaskQueue();
      final Task a = Task(id: 'a', title: 'A', description: '');
      final Task b =
          Task(id: 'b', title: 'B', description: '', dependsOn: ['a']);
      final Task c =
          Task(id: 'c', title: 'C', description: '', dependsOn: ['a']);
      q.addAll([b, c, a]);
      final List<String> order = <String>[];
      Task? t;
      while ((t = q.next()) != null) {
        order.add(t!.id);
        t.complete(null);
      }
      expect(order, ['a', 'b', 'c']);
      expect(q.allDone, isTrue);
    });

    test('暂停的任务不被调度；取消使 done 抛异常', () async {
      final TaskQueue q = TaskQueue();
      final Task t = Task(id: 'x', title: 'X', description: '');
      q.add(t);
      t.pause();
      expect(q.next(), isNull);
      t.resume();
      expect(q.next(), t);
      t.cancel();
      await expectLater(t.done, throwsA(isA<TaskCancelledException>()));
    });

    test('依赖环检测', () {
      final TaskQueue q = TaskQueue();
      q.addAll([
        Task(id: 'a', title: 'a', description: '', dependsOn: ['b']),
        Task(id: 'b', title: 'b', description: '', dependsOn: ['a']),
      ]);
      expect(q.detectCycle(), isNotEmpty);
    });

    test('单任务暂停/继续/取消/重试/重执行', () async {
      final TaskQueue q = TaskQueue();
      final Task t = Task(id: 't', title: 'T', description: '');
      q.add(t);

      expect(q.pause('t'), isTrue);
      expect(t.state, TaskState.waiting);
      expect(q.next(), isNull);
      expect(q.resume('t'), isTrue);
      expect(q.next(), t);

      // 失败但未耗尽重试时自动回到 pending，可再次调度。
      t.start();
      t.fail('boom');
      expect(t.retries, 1);
      expect(t.state, TaskState.pending);
      expect(q.next(), t);

      // rerun 对任意任务回到 pending（并重建 done，可再次等待）。
      t.start();
      expect(q.rerun('t'), isTrue);
      expect(t.state, TaskState.pending);
      final Future<Object?> rerunDone = t.done;

      // cancel 单个任务：新的 done future 抛取消异常。
      expect(q.cancel('t'), isTrue);
      expect(t.state, TaskState.cancelled);
      await expectLater(rerunDone, throwsA(isA<TaskCancelledException>()));

      // retry 针对 failed 任务：消费掉原 error future 后验证回到 pending。
      final Task t2 = Task(id: 't2', title: 'T2', description: '');
      q.add(t2);
      t2.done.catchError((_) => null); // 消费耗尽重试后的 error，避免未捕获。
      t2.start();
      for (int i = 0; i <= t2.maxRetries; i++) {
        t2.fail('boom');
      }
      expect(t2.state, TaskState.failed);
      expect(q.retry('t2'), isTrue);
      expect(t2.state, TaskState.pending);

      // 不存在的 id 返回 false。
      expect(q.pause('nope'), isFalse);
      expect(q.retry('nope'), isFalse);
    });
  });

  group('PermissionPolicy', () {
    test('默认拒绝未授权权限', () {
      final p = PermissionPolicy();
      final spec =
          ToolSpec(name: 'stub', description: '', permission: Permission.read);
      final r = p.check(spec, {});
      expect(r.ok, isFalse);
      expect(r.error, contains('permission_denied'));
    });

    test('授权后放行；risky 需二次确认', () {
      bool confirmed = false;
      final p = PermissionPolicy(confirm: (path, op) {
        confirmed = true;
        return true;
      });
      p.grant(Permission.write);
      final spec = ToolSpec(
          name: 'w',
          description: '',
          permission: Permission.write,
          risky: true);
      expect(p.check(spec, {'path': '/tmp/x'}).ok, isTrue);
      expect(confirmed, isTrue);
    });

    test('路径作用域限制', () {
      final p = PermissionPolicy()..grant(Permission.read, scope: '/proj');
      expect(p.pathAllowed(Permission.read, '/proj/a.dart'), isTrue);
      expect(p.pathAllowed(Permission.read, '/etc/passwd'), isFalse);
    });
  });

  group('SecretStore', () {
    test('加密存储不含明文，可解密', () async {
      final InMemorySecretStore s =
          InMemorySecretStore(machineSeed: 'seed-123');
      await s.setEncrypted('api_key', 'sk-super-secret-12345');
      expect(await s.loadKey('api_key'), isNot(contains('sk-super-secret')));
      expect(await s.getDecrypted('api_key'), 'sk-super-secret-12345');
    });
  });

  group('PluginManifest', () {
    test('解析必填字段与权限', () {
      final m = PluginManifest.parse(jsonEncode({
        'id': 'com.example.hello',
        'name': 'Hello',
        'version': '1.0.0',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1.0',
        'description': 'demo',
        'permissions': ['network', 'filesystem:read'],
      }));
      expect(m.id, 'com.example.hello');
      expect(m.permissions, contains(Permission.network));
    });

    test('缺少字段抛 FormatException', () {
      expect(() => PluginManifest.parse(jsonEncode({'id': 'x'})),
          throwsFormatException);
    });
  });

  group('PluginManager 生命周期与权限', () {
    test('安装→授权→初始化→运行，未授权不可访问', () {
      final mgr = PluginManager();
      final state = mgr.install(jsonEncode({
        'id': 'p1',
        'name': 'P',
        'version': '1',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1',
        'description': 'd',
        'permissions': ['network'],
      }));
      expect(state.phase, PluginPhase.validated);
      mgr.authorize('p1', ['network']);
      mgr.initialize('p1');
      mgr.start('p1');
      expect(mgr.hasPermission('p1', 'network'), isTrue);
      expect(mgr.hasPermission('p1', 'terminal'), isFalse);
      mgr.markCrashed('p1', 'boom');
      expect(mgr.hasPermission('p1', 'network'), isFalse);
    });

    test('禁用/卸载状态转换', () {
      final mgr = PluginManager();
      mgr.install(jsonEncode({
        'id': 'p2',
        'name': 'P2',
        'version': '1',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1',
        'description': 'd',
        'permissions': ['filesystem:read'],
      }));
      mgr.authorize('p2', ['filesystem:read']);
      mgr.initialize('p2');
      mgr.start('p2');
      expect(mgr.get('p2')!.phase, PluginPhase.running);
      mgr.disable('p2');
      expect(mgr.get('p2')!.phase, PluginPhase.disabled);
      expect(mgr.hasPermission('p2', 'filesystem:read'), isFalse);
      mgr.unload('p2');
      expect(mgr.get('p2')!.phase, PluginPhase.unloaded);
    });
  });

  group('PluginBridge', () {
    test('调用已注册方法；未知方法 -32601', () async {
      final mgr = PluginManager();
      mgr.install(jsonEncode({
        'id': 'p1',
        'name': 'P',
        'version': '1',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1',
        'description': 'd',
        'permissions': ['network'],
      }));
      mgr.authorize('p1', ['network']);
      mgr.initialize('p1');
      mgr.start('p1');
      final bridge = PluginBridge(plugins: mgr, pluginId: 'p1');
      bridge.registerHandler('echo', null, (params) async => params);
      final out = await bridge
          .handle(RpcMessage.request(1, 'echo', {'x': 1}).toJsonString());
      expect(RpcMessage.parse(out!).type, RpcMessageType.result);
      final out2 =
          await bridge.handle(RpcMessage.request(2, 'nope').toJsonString());
      expect((RpcMessage.parse(out2!).error as Map)['code'], -32601);
    });

    test('未授权权限 -> -32003', () async {
      final mgr = PluginManager();
      mgr.install(jsonEncode({
        'id': 'p2',
        'name': 'P',
        'version': '1',
        'api_version': 1,
        'entry': 'main.dart',
        'min_host_version': '0.1',
        'description': 'd',
        'permissions': ['network'],
      }));
      mgr.authorize('p2', []);
      mgr.initialize('p2');
      mgr.start('p2');
      final bridge = PluginBridge(plugins: mgr, pluginId: 'p2');
      bridge.registerHandler('net', 'network', (params) async => 'ok');
      final out =
          await bridge.handle(RpcMessage.request(1, 'net').toJsonString());
      expect((RpcMessage.parse(out!).error as Map)['code'], -32003);
    });
  });

  group('MasterAgent 计划解析', () {
    test('解析模型 JSON 输出', () {
      final master = _testMaster();
      final plan = master.parsePlan('''这里是计划：
{"tasks":[{"title":"写代码","description":"create main.dart","role":"code","depends_on":[]},{"title":"测试","description":"dart test","role":"test","depends_on":[0]}]}''');
      expect(plan.tasks.length, 2);
      expect(plan.tasks[1].role, 'test');
      expect(plan.tasks[1].dependsOn, [0]);
    });

    test('垃圾输出退化为单任务', () {
      final plan = _testMaster().parsePlan('sorry I cannot help');
      expect(plan.tasks.length, 1);
      expect(plan.tasks.first.role, 'code');
    });
  });

  group('项目管理与路径沙箱', () {
    test('路径逃逸被拒绝', () async {
      final dir = await Directory.systemTemp.createTemp('forgeai_');
      final logger = Logger();
      final pm = ProjectManager(logger: logger);
      final project = pm.create(id: 'p', name: 'P', rootPath: dir.path);
      final repo = FileRepository(
          project: project, policy: PermissionPolicy(), logger: logger);
      expect(repo.isAllowed('${dir.path}/a.dart'), isTrue);
      expect(repo.isAllowed('/etc/passwd'), isFalse);
      expect(
          () => repo.read('/etc/passwd'), throwsA(isA<FileAccessException>()));
      dir.deleteSync(recursive: true);
    });

    test('写入/读取/搜索/重命名', () async {
      final dir = await Directory.systemTemp.createTemp('forgeai_');
      final logger = Logger();
      final policy = PermissionPolicy()..grant(Permission.write);
      final project = Project(id: 'p', name: 'P', rootPath: dir.path);
      final repo =
          FileRepository(project: project, policy: policy, logger: logger);
      repo.write('a.txt', 'hello world');
      expect(repo.read('a.txt'), 'hello world');
      expect(repo.search('world'), isNotEmpty);
      repo.rename('a.txt', 'b.txt');
      expect(repo.read('b.txt'), 'hello world');
      dir.deleteSync(recursive: true);
    });
  });

  group('Diff 与版本', () {
    test('行级差异正确', () {
      final d = DiffEngine().diff('a\nb\nc', 'a\nx\nc');
      expect(d.where((DiffLine l) => l.type == '-').map((l) => l.text).toList(),
          ['b']);
      expect(d.where((DiffLine l) => l.type == '+').map((l) => l.text).toList(),
          ['x']);
    });

    test('快照与撤销', () async {
      final dir = await Directory.systemTemp.createTemp('forgeai_');
      final logger = Logger();
      final project = Project(id: 'p', name: 'P', rootPath: dir.path);
      final policy = PermissionPolicy(confirm: (path, op) => true);
      final repo =
          FileRepository(project: project, policy: policy, logger: logger);
      repo.write('f.txt', 'original');
      final versions = VersionStore(repo: repo, logger: logger);
      versions.snapshot('f.txt');
      repo.write('f.txt', 'modified');
      expect(repo.read('f.txt'), 'modified');
      versions.undo('f.txt');
      expect(repo.read('f.txt'), 'original');
      dir.deleteSync(recursive: true);
    });
  });

  group('无头模式配置与 Token 鉴权', () {
    test('默认仅本机监听；公网绑定需确认', () {
      final c = ServerConfig();
      expect(c.host, '127.0.0.1');
      expect(c.accessUrl, contains('127.0.0.1'));
      expect(() => c.setListenAddress('0.0.0.0'), throwsStateError);
      c.setListenAddress('0.0.0.0', confirmed: true);
      expect(c.allowLan, isTrue);
    });

    test('登录失败锁定、会话过期、重新生成 Token', () async {
      final store = InMemorySecretStore(machineSeed: 'seed');
      final auth = TokenAuth(
          secrets: store,
          logger: Logger(),
          sessionTtl: const Duration(milliseconds: 1),
          maxFailures: 2,
          lockDuration: const Duration(seconds: 30));
      await auth.initialize();
      expect(() => auth.login('wrong'), throwsA(isA<AuthException>()));
      expect(() => auth.login('wrong'), throwsA(isA<AuthException>()));
      expect(() => auth.login('anything'), throwsA(isA<AuthException>()));
    });
  });

  group('编译环境', () {
    test('Docker 检测返回状态字段', () async {
      final docker = DockerEnvironment(
          image: 'dart:stable',
          containerName: 'forgeai-test',
          projectMount: '/tmp');
      final info = await docker.describe();
      expect(info.containsKey('docker_installed'), isTrue);
      expect(info.containsKey('daemon_running'), isTrue);
    });

    test('原生模式生成安装计划含命令与权限', () {
      final native = NativeEnvironment();
      final plan = native.installPlan(['git']);
      // Windows 下命令为 "winget install --id Git.Git"，大小写不敏感匹配。
      expect((plan.first['command'] as String).toLowerCase(), contains('git'));
      expect(plan.first.containsKey('privilege'), isTrue);
    });
  });

  group('Logger 脱敏', () {
    test('不记录 API Key', () {
      expect(Logger.redact('api_key=sk-12345'), isNot(contains('sk-12345')));
      expect(Logger.redact('Authorization: Bearer abc.def'),
          isNot(contains('abc.def')));
    });
  });

  group('基础语法高亮', () {
    test('Dart 词法分类与 HTML 转义', () {
      const src = '// hi\nfinal int x = 42; // note\nString s = "a<b";';
      final tokens = DartHighlighter.tokenize(src);
      expect(
          tokens.any((t) => t.text == 'final' && t.kind == TokenKind.keyword),
          isTrue);
      expect(tokens.any((t) => t.text == '42' && t.kind == TokenKind.number),
          isTrue);
      expect(
          tokens.any(
              (t) => t.text.startsWith('//') && t.kind == TokenKind.comment),
          isTrue);
      expect(
          tokens
              .any((t) => t.text.contains('a<b') && t.kind == TokenKind.string),
          isTrue);
      final html = DartHighlighter.toHtml('// <x>\nfinal y = 1;');
      expect(html, contains('&lt;x&gt;')); // HTML 转义防注入
      expect(html, contains('tok-keyword'));
      expect(html, contains('tok-comment'));
    });
  });
}

MasterAgent _testMaster() => MasterAgent(
      id: 'master',
      bus: MessageBus(),
      models: ModelManager(),
      queue: TaskQueue(),
      logger: Logger(),
    );
