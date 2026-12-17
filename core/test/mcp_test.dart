import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// MCP 客户端与配置存储的真实进程测试：
/// 本地起一个最小 MCP server（Dart 脚本，stdio + 换行分隔 JSON-RPC），
/// 验证握手、tools/list、tools/call、错误透传、注册进工具注册表、配置读写。
void main() {
  late Directory root;
  late String serverScript;

  const String serverSource = r'''
import 'dart:convert';
import 'dart:io';

void main() {
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    if (line.trim().isEmpty) return;
    final msg = jsonDecode(line) as Map<String, dynamic>;
    final id = msg['id'];
    final method = msg['method']?.toString();
    void reply(Object? result) {
      stdout.writeln(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
    switch (method) {
      case 'initialize':
        reply({
          'protocolVersion': '2024-11-05',
          'capabilities': {'tools': <String, dynamic>{}},
          'serverInfo': {'name': 'fake-mcp', 'version': '1.0.0'},
        });
        break;
      case 'notifications/initialized':
        // 握手完成：主动发一条服务端请求，验证客户端能应答。
        stdout.writeln(jsonEncode({
          'jsonrpc': '2.0',
          'id': 9001,
          'method': 'roots/list',
          'params': <String, dynamic>{},
        }));
        break;
      case 'tools/list':
        reply({
          'tools': [
            {
              'name': 'echo',
              'description': '原样回显文本',
              'inputSchema': {
                'type': 'object',
                'properties': {'text': {'type': 'string'}},
                'required': ['text'],
              },
            },
            {
              'name': 'boom',
              'description': '总是失败',
              'inputSchema': {'type': 'object', 'properties': <String, dynamic>{}},
            },
          ],
        });
        break;
      case 'tools/call':
        final params = msg['params'] as Map<String, dynamic>;
        final args = (params['arguments'] as Map?) ?? <String, dynamic>{};
        if (params['name'] == 'echo') {
          reply({
            'content': [
              {'type': 'text', 'text': 'echo: ${args['text']}'}
            ],
            'isError': false,
          });
        } else {
          reply({
            'content': [
              {'type': 'text', 'text': 'boom 执行失败'}
            ],
            'isError': true,
          });
        }
        break;
      default:
        if (id != null) {
          stdout.writeln(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32601, 'message': 'no such method'},
          }));
        }
    }
  });
}
''';

  setUpAll(() {
    root = Directory.systemTemp.createTempSync('mcp-test-');
    serverScript = '${root.path}/fake_mcp.dart';
    File(serverScript).writeAsStringSync(serverSource);
  });

  tearDownAll(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  McpServerConfig cfg([Map<String, String>? env]) => McpServerConfig(
        name: 'fake',
        command: Platform.resolvedExecutable,
        args: <String>[serverScript],
        env: env ?? const <String, String>{},
      );

  test('握手 + tools/list + tools/call（含错误透传）', () async {
    final McpClient client = McpClient(cfg(), requestTimeout: const Duration(seconds: 20));
    await client.start();
    addTearDown(client.close);

    expect(client.serverName, 'fake-mcp');
    final List<McpToolInfo> tools = await client.listTools();
    expect(tools.map((McpToolInfo t) => t.name), containsAll(<String>['echo', 'boom']));
    expect(tools.first.inputSchema['required'], contains('text'));

    final McpCallResult ok = await client.callTool('echo', <String, dynamic>{'text': '你好'});
    expect(ok.ok, isTrue);
    expect(ok.text, 'echo: 你好');

    final McpCallResult bad = await client.callTool('boom', <String, dynamic>{});
    expect(bad.ok, isFalse);
    expect(bad.text, contains('boom 执行失败'));
  });

  test('McpManager 把 server 工具注册进工具注册表，可直接调用', () async {
    final AgentToolRegistry registry = AgentToolRegistry();
    final McpManager manager = McpManager();
    addTearDown(manager.close);
    final List<McpServerStatus> status =
        await manager.load(<McpServerConfig>[cfg()], registry: registry);

    expect(status.single.ok, isTrue, reason: status.single.error);
    expect(status.single.tools.length, 2);
    expect(registry.get('mcp.fake.echo'), isNotNull);
    expect(registry.toOpenAITools().map((Map<String, dynamic> t) => (t['function'] as Map)['name']),
        contains('mcp_fake_echo'));

    final ToolInvocationResult r = await registry.invoke(const ToolCall(
      'c1',
      'mcp.fake.echo',
      <String, dynamic>{'text': 'hi'},
    ));
    expect(r.ok, isTrue);
    expect(jsonEncode(r.value), contains('echo: hi'));

    // 失败的 MCP 调用要变成工具失败（带服务器返回的原因），而不是假成功。
    final ToolInvocationResult bad = await registry.invoke(const ToolCall(
      'c2',
      'mcp.fake.boom',
      <String, dynamic>{},
    ));
    expect(bad.ok, isFalse);
    expect('${bad.error}', contains('boom'));
  });

  test('命令不存在时给出失败状态而不是抛异常', () async {
    final McpManager manager = McpManager();
    addTearDown(manager.close);
    final List<McpServerStatus> status = await manager.load(<McpServerConfig>[
      McpServerConfig(name: 'ghost', command: '/nonexistent/definitely-not-here'),
    ], registry: AgentToolRegistry());
    expect(status.single.ok, isFalse);
    expect(status.single.error, isNotNull);
  });

  test('配置存储兼容数组与 servers 对象两种写法，并可回写', () async {
    final String path = '${root.path}/mcp.json';
    final McpConfigStore store = McpConfigStore(path);

    File(path).writeAsStringSync(jsonEncode(<Object>[
      <String, dynamic>{
        'name': 'fs',
        'command': 'npx',
        'args': <String>['-y', '@modelcontextprotocol/server-filesystem'],
        'enabled': true,
      },
    ]));
    expect(store.load().single.name, 'fs');
    expect(store.load().single.args.length, 2);

    File(path).writeAsStringSync(jsonEncode(<String, dynamic>{
      'servers': <Object>[
        <String, dynamic>{'name': 'db', 'command': 'uvx', 'args': <String>['mcp-server-sqlite']},
        <String, dynamic>{'name': 'off', 'command': 'x', 'enabled': false},
      ],
    }));
    final List<McpServerConfig> loaded = store.load();
    expect(loaded.map((McpServerConfig c) => c.name), containsAll(<String>['db', 'off']));
    expect(loaded.firstWhere((McpServerConfig c) => c.name == 'off').enabled, isFalse);

    await store.save(<McpServerConfig>[
      McpServerConfig(name: 'fs', command: 'npx', args: const <String>['-y', 'pkg'], env: const <String, String>{'A': '1'}),
    ]);
    final List<McpServerConfig> again = store.load();
    expect(again.single.name, 'fs');
    expect(again.single.env['A'], '1');

    // 坏文件不应拖垮启动
    File(path).writeAsStringSync('{ not json');
    expect(store.load(), isEmpty);
  });
}
