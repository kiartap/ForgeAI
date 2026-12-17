import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late AgentToolRegistry reg;
  late PermissionPolicy policy;
  late SkillRegistry skills;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('selfcfg');
    reg = AgentToolRegistry();
    policy = PermissionPolicy()
      ..grant(Permission.read)
      ..grant(Permission.write);
    skills = SkillRegistry(root: tmp.path);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  void register({McpConfigStore? store, String? dataDir}) {
    registerSelfConfigTools(
      reg,
      policy: policy,
      skills: () => skills,
      mcpStore: store,
      dataDir: dataDir ?? tmp.path,
    );
  }

  Future<Map<String, dynamic>> call(String name,
      [Map<String, dynamic> args = const <String, dynamic>{}]) async {
    final ToolInvocationResult r =
        await reg.invoke(ToolCall('t1', name, args));
    expect(r.ok, isTrue, reason: r.error);
    return (r.value as Map).cast<String, dynamic>();
  }

  test('注册了自我配置工具', () {
    register();
    final List<String> names =
        reg.all.map((RegisteredTool t) => t.name).toList();
    expect(names, containsAll(<String>[
      'env.list',
      'env.install',
      'skill.list',
      'skill.read',
      'skill.save',
      'mcp.list',
      'mcp.add',
      'mcp.remove',
      'self.status',
    ]));
  });

  test('skill.save 真的写进 .forgeai/skills 并能读回', () async {
    register();
    final Map<String, dynamic> saved = await call('skill.save', <String, dynamic>{
      'name': '部署流程',
      'description': '要发布镜像时用',
      'content': '# 步骤\n1. 跑测试\n2. 构建',
    });
    expect(saved['ok'], isTrue);
    final String id = saved['id'] as String;
    expect(File('${skills.dir}/$id/SKILL.md').existsSync(), isTrue);

    final Map<String, dynamic> read =
        await call('skill.read', <String, dynamic>{'id': id});
    expect(read['content'], contains('跑测试'));

    final Map<String, dynamic> list = await call('skill.list');
    expect((list['skills'] as List).length, 1);
  });

  test('没有 write 权限时 skill.save 被拒', () async {
    policy = PermissionPolicy()..grant(Permission.read);
    register();
    final ToolInvocationResult r = await reg.invoke(ToolCall('t', 'skill.save',
        <String, dynamic>{'name': 'x', 'content': 'y'}));
    expect(r.ok, isFalse);
    expect(r.error, contains('permission_denied'));
  });

  test('没有 terminal 权限时 env.install 被拒', () async {
    register();
    final ToolInvocationResult r = await reg
        .invoke(ToolCall('t', 'env.install', <String, dynamic>{
      'tools': <String>['definitely-not-a-real-tool-xyz'],
    }));
    expect(r.ok, isFalse);
    expect(r.error, contains('permission_denied'));
  });

  test('env.list 返回环境画像', () async {
    register();
    final Map<String, dynamic> r = await call('env.list');
    expect(r['tools'], isA<List<dynamic>>());
    expect(r['missing'], isA<List<dynamic>>());
    expect(r.containsKey('package_manager'), isTrue);
  });

  test('mcp.add 写入 mcp.json 并可移除', () async {
    final String path = '${tmp.path}/data/mcp.json';
    final McpConfigStore store = McpConfigStore(path);
    register(store: store);
    final Map<String, dynamic> added = await call('mcp.add', <String, dynamic>{
      'name': 'fs',
      'command': 'npx',
      'args': <String>['-y', '@modelcontextprotocol/server-filesystem', '/tmp'],
    });
    expect(added['ok'], isTrue);
    final List<dynamic> raw =
        jsonDecode(File(path).readAsStringSync()) as List<dynamic>;
    expect(raw.length, 1);
    expect((raw.first as Map)['name'], 'fs');

    await call('mcp.remove', <String, dynamic>{'name': 'fs'});
    final List<dynamic> after =
        jsonDecode(File(path).readAsStringSync()) as List<dynamic>;
    expect(after, isEmpty);
  });

  test('self.status 报告工具与技能数量', () async {
    register();
    final Map<String, dynamic> st = await call('self.status');
    expect(st['skills'], 0);
    expect(st['tools_registered'], greaterThanOrEqualTo(9));
  });
}
