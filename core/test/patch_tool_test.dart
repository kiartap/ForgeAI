import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// fs.patch：精准改几行，比整文件重写省 token，也不会把没动过的部分改走样。
/// 语义照 Claude Code 的 Edit / dsh 的 apply_patch：old 必须在文件里唯一命中。
void main() {
  late Directory dir;
  late AgentToolRegistry reg;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('forgeai_patch_');
    final Workspace ws = Workspace(
      project: Project(id: 'p', name: 'p', rootPath: dir.path),
      policy: PermissionPolicy()
        ..grant(Permission.read)
        ..grant(Permission.write),
      logger: Logger(),
    );
    reg = AgentToolRegistry();
    registerBuiltinTools(reg, workspace: ws);
    File('${dir.path}/a.dart').writeAsStringSync('''
void main() {
  print('hello');
}

int add(int a, int b) => a + b;
''');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<ToolInvocationResult> patch(List<Map<String, String>> edits) =>
      reg.invoke(ToolCall('p', 'fs.patch', <String, dynamic>{
        'path': 'a.dart',
        'edits': edits,
      }));

  test('唯一命中的替换会落盘，其余内容不动', () async {
    final ToolInvocationResult r = await patch(<Map<String, String>>[
      <String, String>{'old': "print('hello');", 'new': "print('hi');"},
    ]);
    expect(r.ok, isTrue, reason: r.error);
    final String after = File('${dir.path}/a.dart').readAsStringSync();
    expect(after, contains("print('hi');"));
    expect(after, contains('int add(int a, int b) => a + b;'));
    expect((r.value as Map)['edits_applied'], 1);
  });

  test('多条替换一起生效', () async {
    final ToolInvocationResult r = await patch(<Map<String, String>>[
      <String, String>{'old': "print('hello');", 'new': "print('hi');"},
      <String, String>{'old': 'a + b', 'new': 'b + a'},
    ]);
    expect(r.ok, isTrue, reason: r.error);
    final String after = File('${dir.path}/a.dart').readAsStringSync();
    expect(after, contains("print('hi');"));
    expect(after, contains('b + a'));
  });

  test('匹配不到就整批不改，并说明是哪一条', () async {
    final String before = File('${dir.path}/a.dart').readAsStringSync();
    final ToolInvocationResult r = await patch(<Map<String, String>>[
      <String, String>{'old': "print('hello');", 'new': "print('hi');"},
      <String, String>{'old': '这句话文件里没有', 'new': 'x'},
    ]);
    expect(r.ok, isFalse);
    expect(r.error, contains('第 2 条'));
    expect(File('${dir.path}/a.dart').readAsStringSync(), before);
  });

  test('命中多处拒绝执行，要求带更多上下文', () async {
    File('${dir.path}/b.txt').writeAsStringSync('x\nx\n');
    final ToolInvocationResult r =
        await reg.invoke(const ToolCall('p2', 'fs.patch', <String, dynamic>{
      'path': 'b.txt',
      'edits': <Map<String, String>>[
        <String, String>{'old': 'x', 'new': 'y'},
      ],
    }));
    expect(r.ok, isFalse);
    expect(r.error, contains('命中'));
  });

  test('缺 edits 直接报错，提示该怎么传', () async {
    final ToolInvocationResult r = await reg.invoke(
        const ToolCall('p3', 'fs.patch', <String, dynamic>{'path': 'a.dart'}));
    expect(r.ok, isFalse);
    expect(r.error, contains('edits'));
  });
}
