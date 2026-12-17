import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Workspace ws;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('forgeai_plan_');
    final Project project =
        Project(id: 'p', name: 'p', rootPath: tmp.path);
    ws = Workspace(
      project: project,
      policy: PermissionPolicy()
        ..grant(Permission.read)
        ..grant(Permission.write),
      logger: Logger(sink: (_) {}),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('计划模式：只出 diff 不落盘，确认后应用可撤销', () async {
    final File f = File('${tmp.path}/a.txt')..writeAsStringSync('old\n');
    ws.beginPlan();
    final Map<String, dynamic> r =
        await ws.writeFile('a.txt', 'new\n', confirmed: true);
    expect(r['written'], isFalse);
    expect(r['dry_run'], isTrue);
    expect(f.readAsStringSync(), 'old\n', reason: '计划模式不能写盘');
    expect(ws.pendingEdits.length, 1);
    expect(ws.pendingEdits.first['path'], 'a.txt');

    final List<Map<String, dynamic>> edits = ws.endPlan();
    expect(ws.dryRun, isFalse);
    await ws.writeFile('a.txt', edits.first['content'] as String,
        confirmed: true);
    expect(f.readAsStringSync(), 'new\n');
    ws.versions.undo('a.txt');
    expect(f.readAsStringSync(), 'old\n', reason: '撤销应回到写前快照');
  });

  test('计划模式：新建文件也挂起，不产生空文件', () async {
    ws.beginPlan();
    final Map<String, dynamic> r = ws.createFile('b.txt', 'x');
    expect(r['dry_run'], isTrue);
    expect(File('${tmp.path}/b.txt').existsSync(), isFalse);
    expect(ws.endPlan().length, 1);
  });

  test('非计划模式下覆盖已有文件不再被确认回调拦死', () async {
    final File f = File('${tmp.path}/c.txt')..writeAsStringSync('1\n');
    // 无 requestConfirm：旧行为会抛「覆盖文件未获用户确认」
    expect(
      () => ws.writeFile('c.txt', '2\n'),
      throwsA(isA<FileAccessException>()),
    );
    // 宿主注入确认回调后放行（无头端就是这么配的）
    final Workspace ws2 = Workspace(
      project: Project(id: 'p2', name: 'p2', rootPath: tmp.path),
      policy: PermissionPolicy()
        ..grant(Permission.read)
        ..grant(Permission.write),
      logger: Logger(sink: (_) {}),
      requestConfirm: (String path, String op, String detail) async => true,
    );
    await ws2.writeFile('c.txt', '2\n');
    expect(f.readAsStringSync(), '2\n');
  });
}
