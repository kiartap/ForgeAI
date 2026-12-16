/// ForgeAI 功能插件示例。
///
/// 演示两类能力：
///  1. 调用宿主能力：自检、列能力、文件读写/搜索/差异、模型、终端、通知；
///  2. 向主控 Agent 注册可由模型调用的工具：
///     - text.stats：统计文本行数/词数/字符数（纯本地执行）；
///     - fs.peek：通过宿主能力读取项目内文件（需 filesystem:read 权限）。
/// 并暴露一个供宿主反向调用的方法 `demo.summary`。
/// 权限不足时按 JSON-RPC 错误码处理，不使宿主崩溃。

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
    // ---- 向主控 Agent 注册工具；失败仅记录，不影响能力演示 ----
    try {
      await p.registerTool(
        name: 'text.stats',
        description: '统计一段文本的行数、词数和字符数。参数 text 为待统计字符串。',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'text': <String, dynamic>{'type': 'string', 'description': '待统计的文本'},
          },
          'required': <dynamic>['text'],
        },
        handler: (Map<String, dynamic> args) async {
          final String text = (args['text'] as String?) ?? '';
          final int lines = text.isEmpty ? 0 : text.split(RegExp(r'\r?\n')).length;
          final int words = text
              .split(RegExp(r'\s+'))
              .where((String w) => w.isNotEmpty)
              .length;
          return <String, dynamic>{
            'lines': lines,
            'words': words,
            'characters': text.length,
          };
        },
      );
      await p.registerTool(
        name: 'fs.peek',
        description: '读取项目内指定文本文件的前 max_chars 个字符。参数 path 为项目相对路径。',
        permission: 'filesystem:read',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'path': <String, dynamic>{'type': 'string', 'description': '项目相对路径'},
            'max_chars': <String, dynamic>{'type': 'integer'},
          },
          'required': <dynamic>['path'],
        },
        handler: (Map<String, dynamic> args) async {
          final String path = (args['path'] as String?) ?? '';
          final int maxChars = (args['max_chars'] as num?)?.toInt() ?? 200;
          final Object? content =
              await p.call('fs.read', <String, dynamic>{'path': path});
          String text = '';
          if (content is Map) text = (content['content'] as String?) ?? '';
          if (text.length > maxChars) text = text.substring(0, maxChars);
          return <String, dynamic>{'path': path, 'content': text};
        },
      );
      p.notify('log', 'registered tools: text.stats, fs.peek');
    } catch (e) {
      p.notify('log', 'tool registration skipped: $e');
    }

    // ---- 提示词钩子演示：插件可改写 / 追加 AI 的系统提示词（需 prompt 权限） ----
    try {
      await p.registerPromptHook(
        name: 'example-concise',
        stage: 'system',
        priority: 100,
        handler: (Map<String, dynamic> ctx) async => <String, dynamic>{
          'append': '[example-plugin 提示词钩子] 回答先给结论，保持简洁，不编造未验证的结果。',
        },
      );
      p.notify('log', 'registered prompt hook: example-concise');
    } catch (e) {
      p.notify('log', 'prompt hook registration skipped: $e');
    }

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
