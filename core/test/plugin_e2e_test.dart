/// 插件系统端到端测试：真实启动 Dart 插件进程，验证双向 RPC 与权限隔离。
///
/// 这些测试不是 mock：它们启动 `dart run` 子进程，走真实 stdio JSON-RPC，
/// 文件真实写入临时目录，宿主反向调用真实返回。

@Timeout(Duration(seconds: 120))
library;

import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

String get _repoRoot {
  // core/test -> 仓库根
  return Directory.current.parent.path;
}

PluginManager _managerWithManifest(String manifestJson) {
  final mgr = PluginManager();
  mgr.install(manifestJson);
  return mgr;
}

String _exampleManifest({List<String>? permissions}) =>
    jsonEncode(<String, dynamic>{
      'id': 'com.forgeai.example',
      'name': 'Example Plugin',
      'version': '1.0.0',
      'api_version': 1,
      'entry': 'main.dart',
      'min_host_version': '0.1.0',
      'description': 'e2e',
      'permissions': permissions ??
          <String>[
            'filesystem:read',
            'filesystem:write',
            'model',
            'terminal',
            'notification',
          ],
    });

Future<bool> _waitFor(bool Function() predicate,
    {Duration timeout = const Duration(seconds: 60)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (predicate()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return predicate();
}

void main() {
  group('插件能力中心（PluginHost）', () {
    test('能力目录包含读写/模型/终端/通知等真实方法', () {
      final logger = Logger();
      final mgr = _managerWithManifest(_exampleManifest());
      final host = PluginHost(
        manager: mgr,
        models: ModelManager(),
        logger: logger,
        workspaceFor: () => null,
      );
      final methods =
          host.capabilitiesJson().map((m) => m['method'] as String).toList();
      expect(methods, contains('fs.read'));
      expect(methods, contains('fs.write'));
      expect(methods, contains('model.complete'));
      expect(methods, contains('terminal.run'));
      expect(methods, contains('notify.emit'));
      expect(methods.length, greaterThanOrEqualTo(14));
    });

    test('未声明权限的能力被拒绝（-32003）', () async {
      final logger = Logger();
      final mgr = _managerWithManifest(
          _exampleManifest(permissions: <String>['notification']));
      mgr.authorize('com.forgeai.example', <String>['notification']);
      mgr.initialize('com.forgeai.example');
      mgr.start('com.forgeai.example');
      final host = PluginHost(
        manager: mgr,
        models: ModelManager(),
        logger: logger,
        workspaceFor: () => null,
      );
      final bridge = host.createBridge('com.forgeai.example');

      final resp = await bridge.handle(
          RpcMessage.request(1, 'fs.read', <String, dynamic>{'path': 'x.dart'})
              .toJsonString());
      final parsed = RpcMessage.parse(resp!);
      expect(parsed.type, RpcMessageType.error);
      expect((parsed.error as Map)['code'], -32003);

      // 无需权限的能力仍可用。
      final ok = await bridge.handle(
          RpcMessage.request(2, 'host.echo', <String, dynamic>{'a': 1})
              .toJsonString());
      expect(RpcMessage.parse(ok!).type, RpcMessageType.result);
    });
  });

  group('插件真实进程 E2E', () {
    test('插件通过 RPC 真实创建文件、推送通知，宿主可反向调用插件方法', () async {
      final dir = await Directory.systemTemp.createTemp('forgeai_plugin_e2e_');
      addTearDown(() => dir.delete(recursive: true));

      final logger = Logger();
      final policy = PermissionPolicy(confirm: (path, op) => true);
      policy.grant(Permission.read);
      policy.grant(Permission.write);
      final project = Project(id: 'p', name: 'P', rootPath: dir.path);
      final workspace =
          Workspace(project: project, policy: policy, logger: logger);
      final models = ModelManager();

      final notifications = <PluginNotificationLike>[];
      final mgr = _managerWithManifest(_exampleManifest());
      final host = PluginHost(
        manager: mgr,
        models: models,
        logger: logger,
        workspaceFor: () => workspace,
        onNotification: (_) {},
      );
      final runner = PluginRunner(
        manager: mgr,
        logger: logger,
        pluginRoot: '$_repoRoot/plugins/example-plugin',
        host: host,
      );

      final entry = '$_repoRoot/plugins/example-plugin/main.dart';
      final result = await runner.load('com.forgeai.example', entry,
          timeout: const Duration(seconds: 60));
      expect(result.ok, isTrue, reason: '插件加载失败: ${result.error}');
      expect(result.descriptor!['plugin'], 'com.forgeai.example');

      final session = runner.session('com.forgeai.example')!;
      session.notifications.listen(notifications.add);

      // 插件在 body 里 fire-and-forget 发起一批调用；等待文件真实落地。
      final demoFile = File('${dir.path}/plugin_demo.txt');
      final written = await _waitFor(() => demoFile.existsSync());
      expect(written, isTrue, reason: '插件未能通过 fs.create 创建文件');
      expect(
          demoFile.readAsStringSync(), contains('Hello from ForgeAI plugin'));

      // 等待 done 通知。
      final done =
          await _waitFor(() => notifications.any((n) => n.method == 'done'));
      expect(done, isTrue, reason: '未收到插件 done 通知');

      // 宿主反向调用插件暴露的方法。
      final reply = await runner.call('com.forgeai.example', 'demo.summary',
          <String, dynamic>{'from': 'host'});
      expect(reply.type, RpcMessageType.result);
      final resultMap = reply.result as Map;
      expect(resultMap['capability'], 'summary');
      expect((resultMap['echo'] as Map)['from'], 'host');

      await runner.unload('com.forgeai.example');
      expect(runner.isRunning('com.forgeai.example'), isFalse);
    });
  });
}
