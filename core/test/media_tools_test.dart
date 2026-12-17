import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 1x1 透明 PNG，用来验证截图落盘与回传。
const String _pxPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

void main() {
  late Directory tmp;
  late Project project;
  late Workspace ws;
  late AgentToolRegistry reg;
  late String binDir;
  late String argsLog;

  Workspace makeWorkspace(String root) => Workspace(
        project: Project(id: 'p1', name: 'demo', rootPath: root),
        policy: PermissionPolicy()
          ..grant(Permission.read)
          ..grant(Permission.write)
          ..grant(Permission.terminal),
        logger: Logger(),
        requestConfirm: (String p, String op, String d) async => true,
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('media');
    binDir = '${tmp.path}/bin';
    Directory(binDir).createSync(recursive: true);
    argsLog = '${tmp.path}/args.log';
    // 假 chromium：把参数记下来，并按 --screenshot=PATH 写一张 PNG。
    File('$binDir/chromium').writeAsStringSync('''#!/bin/bash
printf '%s\\n' "\$@" >> $argsLog
out=""
prev=""
for a in "\$@"; do
  case "\$a" in
    --screenshot=*) out="\${a#--screenshot=}" ;;
  esac
  prev="\$a"
done
if [ -n "\$out" ]; then
  printf '%s' '$_pxPng' | base64 -d > "\$out"
fi
exit 0
''');
    Process.runSync('chmod', <String>['+x', '$binDir/chromium']);
    Toolchain.active = Toolchain(extraPaths: <String>[binDir]);

    final String root = '${tmp.path}/proj';
    Directory(root).createSync(recursive: true);
    project = Project(id: 'p1', name: 'demo', rootPath: root);
    ws = makeWorkspace(root);
    reg = AgentToolRegistry();
    registerMediaTools(reg, workspace: ws, policy: ws.policy);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> shot(Map<String, dynamic> args) async {
    final ToolInvocationResult r =
        await reg.invoke(ToolCall('t', 'shot.page', args));
    expect(r.ok, isTrue, reason: r.error);
    return (r.value as Map).cast<String, dynamic>();
  }

  test('目标解析：外链原样，项目内路径转 file:// 绝对地址', () {
    expect(resolveTarget(ws, 'https://example.com/a?b=1'),
        'https://example.com/a?b=1');
    expect(isExternalTarget('http://x'), isTrue);
    expect(isExternalTarget('index.html'), isFalse);
    final String url = resolveTarget(ws, 'web/index.html');
    expect(url, startsWith('file://'));
    expect(Uri.parse(url).toFilePath(), endsWith('/proj/web/index.html'));
  });

  test('没有浏览器时返回可执行的下一步，而不是抛异常', () async {
    final AgentToolRegistry r2 = AgentToolRegistry();
    registerMediaTools(r2,
        workspace: ws, policy: ws.policy, browserFinder: () => '');
    final ToolInvocationResult res = await r2.invoke(
        ToolCall('t', 'shot.page', <String, dynamic>{'target': 'index.html'}));
    expect(res.ok, isTrue);
    final Map<String, dynamic> r = (res.value as Map).cast<String, dynamic>();
    expect(r['ok'], isFalse);
    expect(r['hint'], contains('env.install'));
  });

  test('截图落盘 .forgeai/shots 并给出可直接贴的 markdown', () async {
    final Map<String, dynamic> r = await shot(<String, dynamic>{
      'target': 'index.html',
      'width': 900,
      'height': 600,
    });
    expect(r['ok'], isTrue);
    expect(r['bytes'], greaterThan(0));
    final String rel = r['path'] as String;
    expect(rel, startsWith('.forgeai/shots/shot-'));
    expect(rel, endsWith('.png'));
    expect(File('${project.rootPath}/$rel').existsSync(), isTrue);
    expect(r['markdown'], '![截图]($rel)');

    // 参数里带上了窗口尺寸与等待预算
    final String log = File(argsLog).readAsStringSync();
    expect(log, contains('--window-size=900,600'));
    expect(log, contains('--headless=new'));
    expect(log, contains('file://'));
  });

  test('full_page 时追加整页长截图参数', () async {
    await shot(<String, dynamic>{'target': 'a.html', 'full_page': true});
    expect(File(argsLog).readAsStringSync(),
        contains('--full-page-screenshot'));
  });

  test('图（含 JSON）能被序列化，路径不出现宿主机绝对前缀', () async {
    final Map<String, dynamic> r = await shot(<String, dynamic>{
      'target': 'index.html',
    });
    final String json = shotJson(r);
    expect(json, contains('.forgeai/shots/'));
    expect(json.contains(project.rootPath), isFalse);
    expect(jsonDecode(json)['ok'], isTrue);
  });

  test('缺少 terminal 权限时截图被拒', () async {
    final AgentToolRegistry r2 = AgentToolRegistry();
    registerMediaTools(r2,
        workspace: ws, policy: PermissionPolicy()..grant(Permission.read));
    final ToolInvocationResult r = await r2
        .invoke(ToolCall('t', 'shot.page', <String, dynamic>{'target': 'x'}));
    expect(r.ok, isFalse);
    expect(r.error, contains('permission_denied'));
  });

  test('内置工具注册后包含 shot.page', () {
    final AgentToolRegistry r3 = AgentToolRegistry();
    registerBuiltinTools(r3, workspace: ws, policy: ws.policy);
    expect(r3.all.map((RegisteredTool t) => t.name), contains('shot.page'));
  });
}
