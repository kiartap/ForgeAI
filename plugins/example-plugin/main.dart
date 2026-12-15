/// ForgeAI 功能插件示例。
///
/// 演示通过宿主能力完成：自检、列出能力、列目录、新建文件、读回、搜索文本、
/// 计算差异、调用模型（若已配置）、执行命令、推送通知；并暴露一个供宿主调用的
/// 反向方法 `demo.summary`。权限不足时按 JSON-RPC 错误码处理，不使宿主崩溃。

import '../sdk/plugin_sdk.dart';

Future<void> main() async {
  final ForgePlugin plugin = ForgePlugin(
    pluginId: 'com.forgeai.example',
    apiVersion: 1,
  );

  // 宿主可通过 runner.call(pluginId, 'demo.summary') 反向调用。
  plugin.on('demo.summary', (Object? params) async => <String, dynamic>{
        'plugin': 'com.forgeai.example',
        'capability': 'summary',
        'echo': params,
      });

  await plugin.run((ForgePlugin p) async {
    void attempt(String label, Future<Object?> Function() fn) {
      // fire-and-forget：一个权限不足不中断整个演示。
      fn().then((Object? r) {
        p.notify('log', '$label -> ok: ${_short(r)}');
      }).catchError((Object e) {
        p.notify('log', '$label -> error: $e');
      });
    }

    attempt('echo', () => p.call('host.echo', <String, dynamic>{'ping': 'pong'}));
    attempt('capabilities', () => p.call('host.capabilities'));
    attempt('fs.list', () => p.call('fs.list'));
    attempt('fs.create', () => p.call('fs.create', <String, dynamic>{
          'path': 'plugin_demo.txt',
          'content': 'Hello from ForgeAI plugin.\nline two\n',
        }));
    attempt('fs.read', () => p.call('fs.read', <String, dynamic>{'path': 'plugin_demo.txt'}));
    attempt('fs.search', () => p.call('fs.search', <String, dynamic>{'query': 'ForgeAI plugin'}));
    attempt('fs.diff', () => p.call('fs.diff', <String, dynamic>{
          'before': 'a\nb\n',
          'after': 'a\nc\n',
        }));
    attempt('model.complete', () => p.call('model.complete', <String, dynamic>{
          'prompt': '只回复 pong',
        }));
    attempt('terminal.run', () => p.call('terminal.run', <String, dynamic>{
          'command': 'echo plugin-ok',
        }));
    p.notify('done', 'example plugin capability tour finished');
  });
}

String _short(Object? value) {
  final String s = value.toString();
  return s.length > 120 ? '${s.substring(0, 120)}…' : s;
}
