import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Directory extra;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fa_tc_');
    extra = Directory('${tmp.path}/extra')..createSync(recursive: true);
  });

  tearDown(() {
    Toolchain.active = Toolchain();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('额外目录与 bin 目录排在系统 PATH 之前', () {
    final Toolchain tc =
        Toolchain(extraPaths: <String>['/opt/x/bin'], binDir: '/data/bin');
    final String sep = Platform.isWindows ? ';' : ':';
    final List<String> parts = tc.pathValue.split(sep);
    expect(parts.first, '/opt/x/bin');
    expect(parts[1], '/data/bin');
    expect(parts.length, greaterThan(2));
  });

  test('which 能在额外目录里找到可执行文件，probe 反映可用状态', () async {
    final File f = File('${extra.path}${Platform.pathSeparator}unzip');
    f.writeAsStringSync('#!/bin/sh\necho fake\n');
    await Process.run('chmod', <String>['+x', f.path]);
    Toolchain.active = Toolchain(extraPaths: <String>[extra.path]);

    expect(Toolchain.active.which('unzip'), isNotEmpty);
    final List<ToolStatus> tools =
        await Toolchain.active.probe(withVersion: false);
    final ToolStatus unzip =
        tools.firstWhere((ToolStatus t) => t.name == 'unzip');
    expect(unzip.ok, isTrue);
    expect(unzip.path, f.path);
  });

  test('命令不存在时给出替代方案和安装命令，普通报错不插手', () {
    Toolchain.active = Toolchain(binDir: '/data/bin');
    final String hint = Toolchain.active.hintFor(
        'unzip -o godot.zip', 127, '/bin/sh: 1: unzip: not found');
    expect(hint, contains('缺少'));
    expect(hint, contains('python3 -m zipfile'));
    expect(hint, contains('/data/bin'));

    final String other = Toolchain.active
        .hintFor('someunknowncmd --flag', 127, 'someunknowncmd: not found');
    expect(other, contains('someunknowncmd'));
    expect(other, contains('不要反复重试'));

    // 业务报错（测试失败）不应被当成环境问题
    expect(Toolchain.active.hintFor('dart test', 1, 'Some tests failed'), '');
  });

  test('runShellCommand 用额外 PATH 执行命令，缺命令时回传 hint', () async {
    final File f = File('${extra.path}${Platform.pathSeparator}famark');
    f.writeAsStringSync('#!/bin/sh\necho from-extra-path\n');
    await Process.run('chmod', <String>['+x', f.path]);
    Toolchain.active = Toolchain(extraPaths: <String>[extra.path]);

    final Map<String, dynamic> ok = await runShellCommand('famark');
    expect(ok['exit_code'], 0);
    expect(ok['stdout'].toString(), contains('from-extra-path'));

    final Map<String, dynamic> bad = await runShellCommand('fa-definitely-missing');
    expect(bad['exit_code'], isNot(0));
    expect(bad['hint'].toString(), contains('fa-definitely-missing'));
  });

  test('extra_paths 配置可保存并读回', () async {
    final Toolchain tc = Toolchain(dataDir: tmp.path);
    await tc.saveExtraPaths(<String>['  /opt/a/bin ', '/opt/a/bin', '']);
    final List<String> back = Toolchain.readExtraPaths(tmp.path);
    expect(back, <String>['/opt/a/bin']);
    expect(File('${tmp.path}/toolchain.json').existsSync(), isTrue);
  });

  test('configure 从数据目录构建 bin 目录与 PATH', () {
    final Toolchain tc =
        Toolchain.configure(dataDir: tmp.path, extraPaths: <String>['/opt/z']);
    expect(tc.binDir, '${tmp.path}/bin');
    expect(tc.pathValue, contains('${tmp.path}/bin'));
    expect(Toolchain.active, same(tc));
  });
}
