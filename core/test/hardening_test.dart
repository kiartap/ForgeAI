import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

List<int> _hex(String s) {
  final String clean = s.replaceAll(RegExp(r'\s'), '');
  final List<int> out = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    out.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return out;
}

void main() {
  group('ChaCha20-Poly1305 RFC 8439 §2.8.2 测试向量', () {
    test('加密结果逐字节匹配向量，解密还原明文', () {
      final List<int> key = _hex(
          '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f');
      final List<int> nonce = _hex('070000004041424344454647');
      final List<int> aad = _hex('50515253c0c1c2c3c4c5c6c7');
      const String plainStr =
          "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
      final List<int> plain = utf8.encode(plainStr);
      final List<int> expectCt = _hex(
          'd31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6'
          '3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36'
          '92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc'
          '3ff4def08e4b7a9de576d26586cec64b6116');
      final List<int> expectTag = _hex('1ae10b594f09e26a7e902ecbd0600691');

      final ChaCha20Poly1305 aead = ChaCha20Poly1305(key);
      final List<int> blob = aead.encryptWithNonce(plain, nonce, aad: aad);
      expect(blob.sublist(0, 12), nonce);
      expect(blob.sublist(12, blob.length - 16), expectCt);
      expect(blob.sublist(blob.length - 16), expectTag);
      expect(utf8.decode(aead.decrypt(blob, aad: aad)), plainStr);
    });

    test('篡改密文/标签/AAD 均被拒绝', () {
      final ChaCha20Poly1305 aead = ChaCha20Poly1305(List<int>.filled(32, 7));
      final List<int> blob =
          aead.encrypt(utf8.encode('secret'), aad: utf8.encode('aad'));
      final List<int> bad = List<int>.from(blob)..[20] ^= 1;
      expect(() => aead.decrypt(bad, aad: utf8.encode('aad')),
          throwsA(isA<AeadException>()));
      expect(() => aead.decrypt(blob, aad: utf8.encode('other')),
          throwsA(isA<AeadException>()));
    });
  });

  group('SecretStore v2 加密', () {
    test('使用随机 nonce：相同明文两次密文不同，且不含明文', () {
      final InMemorySecretStore s = InMemorySecretStore(machineSeed: 'seed-A');
      final String c1 = s.encrypt('sk-test-plaintext-123');
      final String c2 = s.encrypt('sk-test-plaintext-123');
      expect(c1, startsWith('v2:'));
      expect(c1, isNot(equals(c2)));
      expect(c1.contains('sk-test'), isFalse);
      expect(s.decrypt(c1), 'sk-test-plaintext-123');
      expect(s.decrypt(c2), 'sk-test-plaintext-123');
    });

    test('篡改密文抛出异常；不同 seed 不能解密', () {
      final InMemorySecretStore a = InMemorySecretStore(machineSeed: 'seed-A');
      final String c = a.encrypt('hello');
      final List<int> raw = base64.decode(c.substring(3));
      raw[raw.length - 1] ^= 0x01;
      final String tampered = 'v2:${base64.encode(raw)}';
      expect(() => a.decrypt(tampered), throwsA(isA<AeadException>()));
      final InMemorySecretStore b = InMemorySecretStore(machineSeed: 'seed-B');
      expect(() => b.decrypt(c), throwsA(isA<AeadException>()));
    });

    test('兼容旧 v1 XOR 密文（只读）', () {
      const String seed = 'legacy-seed';
      const String plain = 'legacy-key-value';
      final List<int> data = utf8.encode(plain);
      final List<int> key = utf8.encode(seed);
      final List<int> xor = <int>[
        for (int i = 0; i < data.length; i++) data[i] ^ key[i % key.length],
      ];
      final String legacy = base64.encode(xor);
      final InMemorySecretStore s = InMemorySecretStore(machineSeed: seed);
      expect(s.decrypt(legacy), plain);
    });

    test('空 machineSeed 被拒绝', () {
      expect(() => InMemorySecretStore(machineSeed: ''),
          throwsA(isA<ArgumentError>()));
    });

    test('loadOrCreateMachineSeed 生成随机种子并持久化复用', () async {
      final Directory dir =
          Directory.systemTemp.createTempSync('forgeai_seed_test_');
      try {
        final String seed1 = await loadOrCreateMachineSeed(dir);
        expect(seed1.length, greaterThan(20));
        final String seed2 = await loadOrCreateMachineSeed(dir);
        expect(seed2, seed1);
        final String seed3 =
            await loadOrCreateMachineSeed(dir, envSeed: 'explicit');
        expect(seed3, 'explicit');
        expect(File('${dir.path}/machine.seed').existsSync(), isTrue);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('FileRepository 路径沙箱（符号链接）', () {
    late Directory root;
    late Directory outside;
    late FileRepository repo;

    setUp(() {
      final Directory base =
          Directory.systemTemp.createTempSync('forgeai_sandbox_');
      root = Directory('${base.path}/project')..createSync();
      outside = Directory('${base.path}/outside')..createSync();
      File('${outside.path}/secret.txt').writeAsStringSync('top-secret');
      File('${root.path}/inside.txt').writeAsStringSync('ok');
      repo = FileRepository(
        project: Project(id: 'p', name: 'p', rootPath: root.path),
        policy: PermissionPolicy()..grant(Permission.read),
        logger: Logger(),
      );
    });

    tearDown(() {
      root.parent.deleteSync(recursive: true);
    });

    test('普通路径允许，../ 逃逸被拒绝', () {
      expect(repo.isAllowed('inside.txt'), isTrue);
      expect(repo.read('inside.txt'), 'ok');
      expect(repo.isAllowed('../outside/secret.txt'), isFalse);
      expect(() => repo.read('../outside/secret.txt'),
          throwsA(isA<FileAccessException>()));
    });

    test('指向外部目录的 symlink 不能逃逸', () {
      Link('${root.path}/escape').createSync(outside.path);
      Link('${root.path}/secret_link.txt')
          .createSync('${outside.path}/secret.txt');
      expect(repo.isAllowed('escape/secret.txt'), isFalse);
      expect(repo.isAllowed('secret_link.txt'), isFalse);
      expect(() => repo.read('escape/secret.txt'),
          throwsA(isA<FileAccessException>()));
      expect(() => repo.read('secret_link.txt'),
          throwsA(isA<FileAccessException>()));
      expect(() => repo.write('secret_link.txt', 'pwned', confirmed: true),
          throwsA(isA<FileAccessException>()));
      expect(
          File('${outside.path}/secret.txt').readAsStringSync(), 'top-secret');
      // 目录列举本身不跟随链接，不泄露内容
      expect(repo.search('top-secret'), isEmpty);
    });
  });

  group('ModelClient 重试/取消/流式', () {
    late HttpServer server;
    late SecretStore secrets;
    late ModelManager models;
    late int attempts;

    Future<HttpServer> startServer(
        Future<void> Function(HttpRequest req, int attempt) handler) async {
      final HttpServer s =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      s.listen((HttpRequest req) async {
        attempts += 1;
        await handler(req, attempts);
      });
      return s;
    }

    setUp(() {
      attempts = 0;
      secrets = InMemorySecretStore(machineSeed: 'model-test-seed');
      models = ModelManager(secrets: SecretStoreRef(secrets));
    });

    tearDown(() async {
      try {
        await server.close(force: true);
      } catch (_) {}
    });

    ModelConfig cfgFor(HttpServer s, {int maxRetries = 2}) {
      final ModelConfig cfg = ModelConfig(
        id: 'default',
        name: 't',
        baseUrl: 'http://127.0.0.1:${s.port}/v1',
        apiKeyRef: 'model/default/key',
        modelId: 'mock',
        maxRetries: maxRetries,
        timeout: const Duration(seconds: 5),
      );
      models.register(cfg);
      return cfg;
    }

    test('HTTP 400 不重试（仅尝试一次）', () async {
      server = await startServer((HttpRequest req, int attempt) async {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 400;
        req.response.write('{"error":"bad request"}');
        await req.response.close();
      });
      await secrets.setEncrypted('model/default/key', 'sk-x');
      cfgFor(server);
      await expectLater(
        models.complete('default', 'hi'),
        throwsA(isA<ModelCallException>()
            .having((ModelCallException e) => e.statusCode, 'status', 400)),
      );
      expect(attempts, 1);
    });

    test('HTTP 500 重试后成功', () async {
      server = await startServer((HttpRequest req, int attempt) async {
        await utf8.decoder.bind(req).join();
        if (attempt < 3) {
          req.response.statusCode = 500;
          req.response.write('err');
        } else {
          req.response.statusCode = 200;
          req.response.write(jsonEncode(<String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{'content': 'ok-after-retry'},
              },
            ],
          }));
        }
        await req.response.close();
      });
      await secrets.setEncrypted('model/default/key', 'sk-x');
      cfgFor(server, maxRetries: 2);
      final String out = await models.complete('default', 'hi');
      expect(out, 'ok-after-retry');
      expect(attempts, 3);
    });

    test('取消令牌中止进行中的请求', () async {
      final Completer<void> release = Completer<void>();
      server = await startServer((HttpRequest req, int attempt) async {
        await utf8.decoder.bind(req).join();
        await release.future; // 永不响应，等待取消
      });
      await secrets.setEncrypted('model/default/key', 'sk-x');
      cfgFor(server, maxRetries: 5);
      final CancelToken token = CancelToken();
      Timer(const Duration(milliseconds: 150), () => token.cancel('user'));
      await expectLater(
        models.client.complete(
          models.get('default')!,
          'hi',
          cancel: token,
        ),
        throwsA(isA<ModelCallException>().having(
            (ModelCallException e) => e.cancelled, 'cancelled', isTrue)),
      );
      release.complete();
    });

    test('流式补全逐块回调并拼接完整文本', () async {
      server = await startServer((HttpRequest req, int attempt) async {
        final String body = await utf8.decoder.bind(req).join();
        final Map<String, dynamic> payload =
            jsonDecode(body) as Map<String, dynamic>;
        expect(payload['stream'], isTrue);
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('text', 'event-stream');
        req.response.add(utf8.encode('data: ${jsonEncode(<String, dynamic>{
              'choices': <dynamic>[
                <String, dynamic>{
                  'delta': <String, dynamic>{'content': '你好'}
                }
              ]
            })}\n\n'));
        req.response.add(utf8.encode('data: ${jsonEncode(<String, dynamic>{
              'choices': <dynamic>[
                <String, dynamic>{
                  'delta': <String, dynamic>{'content': '世界'}
                }
              ]
            })}\n\n'));
        req.response.add(utf8.encode('data: [DONE]\n\n'));
        await req.response.close();
      });
      await secrets.setEncrypted('model/default/key', 'sk-x');
      cfgFor(server);
      final List<String> deltas = <String>[];
      final String full =
          await models.complete('default', 'hi', onDelta: deltas.add);
      expect(full, '你好世界');
      expect(deltas, <String>['你好', '世界']);
    });
  });

  group('内置工具 + 工具回路', () {
    late Directory dir;
    late Workspace ws;
    late AgentToolRegistry registry;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('forgeai_tools_');
      ws = Workspace(
        project: Project(id: 'p', name: 'p', rootPath: dir.path),
        policy: PermissionPolicy()
          ..grant(Permission.read)
          ..grant(Permission.write)
          ..grant(Permission.terminal),
        logger: Logger(),
      );
      registry = AgentToolRegistry();
      registerBuiltinTools(registry, workspace: ws);
    });

    tearDown(() {
      dir.deleteSync(recursive: true);
    });

    test('fs.create / fs.read / fs.search / fs.write / terminal.run', () async {
      final ToolInvocationResult created = await registry.invoke(const ToolCall(
          '1',
          'fs.create',
          <String, dynamic>{'path': 'a.txt', 'content': 'hello forge'}));
      expect(created.ok, isTrue);
      expect(File('${dir.path}/a.txt').readAsStringSync(), 'hello forge');

      final ToolInvocationResult read = await registry.invoke(
          const ToolCall('2', 'fs.read', <String, dynamic>{'path': 'a.txt'}));
      expect(read.ok, isTrue);
      expect((read.value as Map)['content'], 'hello forge');

      final ToolInvocationResult search = await registry.invoke(const ToolCall(
          '3', 'fs.search', <String, dynamic>{'query': 'forge'}));
      expect((search.value as Map)['hits'], hasLength(1));

      final ToolInvocationResult write = await registry.invoke(const ToolCall(
          '4',
          'fs.write',
          <String, dynamic>{'path': 'a.txt', 'content': 'hello world'}));
      expect(write.ok, isTrue);
      expect(File('${dir.path}/a.txt').readAsStringSync(), 'hello world');

      final ToolInvocationResult run = await registry
          .invoke(const ToolCall('5', 'terminal.run', <String, dynamic>{
        'command': 'echo hi-terminal',
        'timeout_seconds': 10,
      }));
      expect(run.ok, isTrue);
      expect((run.value as Map)['exit_code'], 0);
      expect((run.value as Map)['stdout'].toString(), contains('hi-terminal'));
    });

    test('未授权 write/terminal 时拒绝执行', () async {
      final AgentToolRegistry limited = AgentToolRegistry();
      registerBuiltinTools(
        limited,
        workspace: ws,
        policy: PermissionPolicy()..grant(Permission.read),
      );
      final ToolInvocationResult r = await limited.invoke(const ToolCall('x',
          'fs.write', <String, dynamic>{'path': 'b.txt', 'content': 'no'}));
      expect(r.ok, isFalse);
      expect(File('${dir.path}/b.txt').existsSync(), isFalse);
      final ToolInvocationResult t = await limited.invoke(const ToolCall(
          'y', 'terminal.run', <String, dynamic>{'command': 'echo no'}));
      expect(t.ok, isFalse);
    });

    test('SubAgent 工具回路：模型请求 fs.create 后文件真实落盘', () async {
      final SecretStore secrets = InMemorySecretStore(machineSeed: 'loop-seed');
      await secrets.setEncrypted('model/default/key', 'sk-x');
      final MessageBus bus = MessageBus();
      int calls = 0;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        calls += 1;
        final Map<String, dynamic> resp;
        if (calls == 1) {
          resp = <String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': '',
                  'tool_calls': <dynamic>[
                    <String, dynamic>{
                      'id': 'call_1',
                      'type': 'function',
                      'function': <String, dynamic>{
                        'name': 'fs.create',
                        'arguments': jsonEncode(<String, dynamic>{
                          'path': 'hello.dart',
                          'content': 'void main() {}\n',
                        }),
                      },
                    },
                  ],
                },
              },
            ],
          };
        } else {
          resp = <String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': '已创建 hello.dart。',
                },
              },
            ],
          };
        }
        req.response.statusCode = 200;
        req.response.write(jsonEncode(resp));
        await req.response.close();
      });
      try {
        final ModelManager mm = ModelManager(secrets: SecretStoreRef(secrets));
        mm.register(ModelConfig(
          id: 'default',
          name: 'mock',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          apiKeyRef: 'model/default/key',
          modelId: 'mock',
          timeout: const Duration(seconds: 5),
        ));
        final SubAgent agent = SubAgent(
          id: 'sub-code',
          role: 'code',
          description: 'code',
          bus: bus,
          models: mm,
          logger: Logger(),
          modelConfigId: 'default',
          toolRegistry: registry,
        );
        final AgentResult result = await agent.execute(AgentTask(
          id: 't1',
          title: '创建文件',
          description: '创建 hello.dart',
          role: 'code',
        ));
        expect(result.ok, isTrue);
        expect(calls, 2);
        expect(File('${dir.path}/hello.dart').readAsStringSync(),
            'void main() {}\n');
        expect(result.output['model_output'], '已创建 hello.dart。');
      } finally {
        await server.close(force: true);
        bus.dispose();
      }
    });

    test('SubAgent 未配置模型且无可用工具时明确失败（不再假成功）', () async {
      final ModelManager mm = ModelManager(
          secrets: SecretStoreRef(InMemorySecretStore(machineSeed: 's')));
      final MessageBus bus = MessageBus();
      final SubAgent agent = SubAgent(
        id: 'sub-test',
        role: 'test',
        description: 'test',
        bus: bus,
        models: mm,
        logger: Logger(),
      );
      final AgentResult result = await agent.execute(AgentTask(
        id: 't2',
        title: '运行测试',
        description: 'run tests',
        role: 'test',
      ));
      expect(result.ok, isFalse);
      expect(result.error, contains('未配置模型'));
      bus.dispose();
    });
  });

  group('任务取消 / 暂停 / 队列单飞', () {
    test('运行中任务暂停阻塞检查点，继续后恢复；取消抛出取消异常', () async {
      final Task task = Task(id: 't', title: 'T', description: '');
      task.start();
      final List<String> steps = <String>[];
      final Future<void> run = () async {
        for (int i = 0; i < 3; i++) {
          await task.control.checkpoint();
          steps.add('step$i');
        }
      }();
      task.pause();
      expect(task.state, TaskState.waiting);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      // 当前检查点放行后，下一个检查点被暂停阻塞：不会跑完 3 步。
      expect(steps.length, lessThan(3));
      final int beforeResume = steps.length;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(steps.length, beforeResume);
      task.resume();
      expect(task.state, TaskState.running);
      await run;
      expect(steps, hasLength(3));
      task.complete('ok');
      expect(task.state, TaskState.done);
    });

    test('取消唤醒暂停中的任务', () async {
      final Task task = Task(id: 't2', title: 'T', description: '');
      task.start();
      task.pause();
      final Future<void> pending = task.control.checkpoint();
      task.cancel();
      await expectLater(pending, throwsA(isA<OperationCancelledException>()));
      expect(task.state, TaskState.cancelled);
    });

    test('MasterAgent.runQueue 单飞：并发调用返回同一个 Future', () async {
      final MessageBus bus = MessageBus();
      final ModelManager mm = ModelManager(
          secrets: SecretStoreRef(InMemorySecretStore(machineSeed: 'sf')));
      final MasterAgent master = MasterAgent(
        id: 'master',
        bus: bus,
        models: mm,
        queue: TaskQueue(),
        logger: Logger(),
      );
      final Future<Map<String, AgentResult>> f1 = master.runQueue();
      final Future<Map<String, AgentResult>> f2 = master.runQueue();
      expect(identical(f1, f2), isTrue);
      expect(await f1, isEmpty);
      bus.dispose();
    });
  });

  group('TokenAuth 加固', () {
    test('按来源锁定：A 被锁不影响 B 登录', () async {
      final InMemorySecretStore store =
          InMemorySecretStore(machineSeed: 'auth-seed');
      final TokenAuth auth = TokenAuth(
        secrets: store,
        logger: Logger(),
        maxFailures: 2,
        lockDuration: const Duration(minutes: 1),
      );
      await auth.initialize(userConfiguredToken: 'right-token');
      for (int i = 0; i < 2; i++) {
        expect(() => auth.login('wrong', clientId: 'A'), throwsException);
      }
      expect(
        () => auth.login('right-token', clientId: 'A'),
        throwsA(isA<AuthException>()
            .having((AuthException e) => e.code, 'code', 'locked')),
      );
      final String session = auth.login('right-token', clientId: 'B');
      auth.authorize(session, clientId: 'B');
      expect(session, isNotEmpty);
    });

    test('令牌桶限流：突发耗尽后返回 rate_limited', () async {
      final InMemorySecretStore store =
          InMemorySecretStore(machineSeed: 'auth-seed-2');
      final TokenAuth auth = TokenAuth(
        secrets: store,
        logger: Logger(),
        burst: 3,
        refillPerSecond: 0.001,
      );
      await auth.initialize(userConfiguredToken: 'tok');
      final String session = auth.login('tok', clientId: 'C');
      auth.authorize(session, clientId: 'C'); // 第 1 次消耗
      auth.authorize(session, clientId: 'C'); // 第 2 次消耗
      auth.authorize(session, clientId: 'C'); // 第 3 次消耗
      expect(
        () => auth.authorize(session, clientId: 'C'),
        throwsA(isA<AuthException>()
            .having((AuthException e) => e.code, 'code', 'rate_limited')),
      );
    });
  });
}
